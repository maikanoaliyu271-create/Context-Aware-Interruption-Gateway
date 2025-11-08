;; graceful-deferral
;; Queues and re-requests interruptions at the next viable breakpoint
;; Manages deferred interruption requests with priority and timing control

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-queue-full (err u201))
(define-constant err-not-found (err u202))
(define-constant err-invalid-priority (err u203))
(define-constant err-already-processed (err u204))
(define-constant err-too-early (err u205))
(define-constant err-invalid-breakpoint (err u206))

;; Queue Configuration
(define-constant max-priority u100)
(define-constant min-priority u0)
(define-constant default-breakpoint-interval u10)

;; Data Variables
(define-data-var max-queue-size uint u100)
(define-data-var current-queue-size uint u0)
(define-data-var total-deferrals uint u0)
(define-data-var total-resubmissions uint u0)
(define-data-var successful-resubmissions uint u0)
(define-data-var breakpoint-interval uint default-breakpoint-interval)
(define-data-var next-request-id uint u1)

;; Data Maps
(define-map deferred-requests
  { request-id: uint }
  {
    submitter: principal,
    priority: uint,
    reason: (string-ascii 256),
    urgency: uint,
    cost: uint,
    reversibility: bool,
    deferred-at: uint,
    next-retry-block: uint,
    retry-count: uint,
    max-retries: uint,
    processed: bool,
    successful: bool
  }
)

(define-map request-queue
  { queue-index: uint }
  { request-id: uint }
)

(define-map submitter-deferral-stats
  { submitter: principal }
  {
    total-deferrals: uint,
    pending-deferrals: uint,
    successful-resubmissions: uint,
    failed-resubmissions: uint
  }
)

(define-map breakpoints
  { block-height: uint }
  {
    is-breakpoint: bool,
    reason: (string-ascii 128),
    created-by: principal
  }
)

;; Private Functions

;; Calculate priority score based on urgency and cost
(define-private (calculate-priority (urgency uint) (cost uint))
  (let
    (
      (urgency-weight u60)
      (cost-weight u40)
      (weighted-urgency (/ (* urgency urgency-weight) u100))
      (weighted-cost (/ (* (- max-priority cost) cost-weight) u100))
    )
    (+ weighted-urgency weighted-cost)
  )
)

;; Check if current block is a valid breakpoint
(define-private (is-breakpoint (block uint))
  (match (map-get? breakpoints { block-height: block })
    breakpoint-data (get is-breakpoint breakpoint-data)
    false
  )
)

;; Check if request can be retried
(define-private (can-retry (request-id uint))
  (match (map-get? deferred-requests { request-id: request-id })
    request-data
      (and
        (not (get processed request-data))
        (< (get retry-count request-data) (get max-retries request-data))
        (>= stacks-block-height (get next-retry-block request-data))
      )
    false
  )
)

;; Update submitter deferral statistics
(define-private (update-deferral-stats (submitter principal) (success bool))
  (let
    (
      (current-stats (default-to
        { total-deferrals: u0, pending-deferrals: u0, successful-resubmissions: u0, failed-resubmissions: u0 }
        (map-get? submitter-deferral-stats { submitter: submitter })
      ))
      (new-pending (if success
        (- (get pending-deferrals current-stats) u1)
        (get pending-deferrals current-stats)
      ))
      (new-successful (if success
        (+ (get successful-resubmissions current-stats) u1)
        (get successful-resubmissions current-stats)
      ))
      (new-failed (if (not success)
        (+ (get failed-resubmissions current-stats) u1)
        (get failed-resubmissions current-stats)
      ))
    )
    (map-set submitter-deferral-stats
      { submitter: submitter }
      {
        total-deferrals: (get total-deferrals current-stats),
        pending-deferrals: new-pending,
        successful-resubmissions: new-successful,
        failed-resubmissions: new-failed
      }
    )
  )
)

;; Public Functions

;; Defer an interruption request to the queue
(define-public (defer-interruption (urgency uint) (cost uint) (reversibility bool) (reason (string-ascii 256)) (max-retries uint))
  (let
    (
      (request-id (var-get next-request-id))
      (priority (calculate-priority urgency cost))
      (submitter tx-sender)
      (next-retry (+ stacks-block-height (var-get breakpoint-interval)))
    )
    ;; Check queue capacity
    (asserts! (< (var-get current-queue-size) (var-get max-queue-size)) err-queue-full)
    (asserts! (<= priority max-priority) err-invalid-priority)
    
    ;; Store deferred request
    (map-set deferred-requests
      { request-id: request-id }
      {
        submitter: submitter,
        priority: priority,
        reason: reason,
        urgency: urgency,
        cost: cost,
        reversibility: reversibility,
        deferred-at: stacks-block-height,
        next-retry-block: next-retry,
        retry-count: u0,
        max-retries: max-retries,
        processed: false,
        successful: false
      }
    )
    
    ;; Update queue
    (map-set request-queue
      { queue-index: (var-get current-queue-size) }
      { request-id: request-id }
    )
    
    ;; Update statistics
    (var-set next-request-id (+ request-id u1))
    (var-set current-queue-size (+ (var-get current-queue-size) u1))
    (var-set total-deferrals (+ (var-get total-deferrals) u1))
    
    ;; Update submitter stats
    (let
      (
        (stats (default-to
          { total-deferrals: u0, pending-deferrals: u0, successful-resubmissions: u0, failed-resubmissions: u0 }
          (map-get? submitter-deferral-stats { submitter: submitter })
        ))
      )
      (map-set submitter-deferral-stats
        { submitter: submitter }
        {
          total-deferrals: (+ (get total-deferrals stats) u1),
          pending-deferrals: (+ (get pending-deferrals stats) u1),
          successful-resubmissions: (get successful-resubmissions stats),
          failed-resubmissions: (get failed-resubmissions stats)
        }
      )
    )
    
    (ok { request-id: request-id, priority: priority, next-retry-block: next-retry })
  )
)

;; Attempt to resubmit a deferred request
(define-public (resubmit-request (request-id uint))
  (let
    (
      (request-data (unwrap! (map-get? deferred-requests { request-id: request-id }) err-not-found))
    )
    ;; Validate request can be retried
    (asserts! (can-retry request-id) err-too-early)
    (asserts! (not (get processed request-data)) err-already-processed)
    (asserts! (>= stacks-block-height (get next-retry-block request-data)) err-too-early)
    
    ;; Update retry information
    (map-set deferred-requests
      { request-id: request-id }
      (merge request-data {
        retry-count: (+ (get retry-count request-data) u1),
        next-retry-block: (+ stacks-block-height (var-get breakpoint-interval)),
        successful: true
      })
    )
    
    ;; Update statistics
    (var-set total-resubmissions (+ (var-get total-resubmissions) u1))
    (var-set successful-resubmissions (+ (var-get successful-resubmissions) u1))
    
    (ok { request-id: request-id, retry-count: (+ (get retry-count request-data) u1) })
  )
)

;; Mark a request as processed
(define-public (mark-processed (request-id uint) (successful bool))
  (let
    (
      (request-data (unwrap! (map-get? deferred-requests { request-id: request-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get submitter request-data)) err-owner-only)
    (asserts! (not (get processed request-data)) err-already-processed)
    
    ;; Update request
    (map-set deferred-requests
      { request-id: request-id }
      (merge request-data {
        processed: true,
        successful: successful
      })
    )
    
    ;; Update submitter stats
    (update-deferral-stats (get submitter request-data) successful)
    
    ;; Decrease queue size
    (var-set current-queue-size (- (var-get current-queue-size) u1))
    
    (ok true)
  )
)

;; Register a breakpoint for request processing
(define-public (register-breakpoint (block uint) (reason (string-ascii 128)))
  (begin
    (asserts! (> block stacks-block-height) err-invalid-breakpoint)
    (map-set breakpoints
      { block-height: block }
      {
        is-breakpoint: true,
        reason: reason,
        created-by: tx-sender
      }
    )
    (ok true)
  )
)

;; Update breakpoint interval (owner only)
(define-public (set-breakpoint-interval (new-interval uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (var-set breakpoint-interval new-interval))
  )
)

;; Read-only Functions

;; Get deferred request details
(define-read-only (get-deferred-request (request-id uint))
  (map-get? deferred-requests { request-id: request-id })
)

;; Get queue status
(define-read-only (get-queue-status)
  (ok {
    current-size: (var-get current-queue-size),
    max-size: (var-get max-queue-size),
    utilization: (if (> (var-get max-queue-size) u0)
      (/ (* (var-get current-queue-size) u100) (var-get max-queue-size))
      u0
    )
  })
)

;; Get deferral statistics
(define-read-only (get-deferral-stats)
  (ok {
    total-deferrals: (var-get total-deferrals),
    total-resubmissions: (var-get total-resubmissions),
    successful-resubmissions: (var-get successful-resubmissions),
    current-queue-size: (var-get current-queue-size)
  })
)

;; Get submitter deferral statistics
(define-read-only (get-submitter-deferral-stats (submitter principal))
  (map-get? submitter-deferral-stats { submitter: submitter })
)

;; Check if block is a breakpoint
(define-read-only (check-breakpoint (block uint))
  (ok (is-breakpoint block))
)

;; Get breakpoint interval
(define-read-only (get-breakpoint-interval)
  (ok (var-get breakpoint-interval))
)

