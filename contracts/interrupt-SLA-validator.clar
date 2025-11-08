;; interrupt-SLA-validator
;; Checks urgency, reversibility, and long-term cost of interruption requests
;; Validates interruptions against strict SLA thresholds

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-invalid-urgency (err u101))
(define-constant err-invalid-cost (err u102))
(define-constant err-sla-not-met (err u103))
(define-constant err-not-found (err u104))
(define-constant err-duplicate-request (err u105))

;; Score bounds
(define-constant min-score u0)
(define-constant max-score u100)

;; Data Variables - SLA Thresholds
(define-data-var urgency-threshold uint u75)
(define-data-var max-cost-threshold uint u50)
(define-data-var min-reversibility-score uint u60)
(define-data-var composite-sla-threshold uint u70)
(define-data-var total-evaluations uint u0)
(define-data-var approved-count uint u0)
(define-data-var rejected-count uint u0)

;; Data Maps
(define-map interruption-requests
  { request-id: uint }
  {
    submitter: principal,
    urgency: uint,
    cost: uint,
    reversibility: bool,
    reversibility-score: uint,
    reason: (string-ascii 256),
    approved: bool,
    composite-score: uint,
    block-height: uint,
    timestamp: uint
  }
)

(define-map request-history
  { submitter: principal, index: uint }
  { request-id: uint }
)

(define-map submitter-stats
  { submitter: principal }
  {
    total-requests: uint,
    approved-requests: uint,
    rejected-requests: uint,
    average-urgency: uint,
    average-cost: uint
  }
)

;; Private Functions

;; Calculate composite SLA score from urgency, cost, and reversibility
(define-private (calculate-composite-score (urgency uint) (cost uint) (reversibility-score uint))
  (let
    (
      (urgency-weight u40)
      (cost-weight u30)
      (reversibility-weight u30)
      (weighted-urgency (/ (* urgency urgency-weight) u100))
      (weighted-cost (/ (* (- max-score cost) cost-weight) u100))
      (weighted-reversibility (/ (* reversibility-score reversibility-weight) u100))
    )
    (+ (+ weighted-urgency weighted-cost) weighted-reversibility)
  )
)

;; Convert boolean reversibility to score
(define-private (reversibility-to-score (reversible bool))
  (if reversible max-score min-score)
)

;; Validate urgency score is within bounds
(define-private (is-valid-urgency (urgency uint))
  (and (>= urgency min-score) (<= urgency max-score))
)

;; Validate cost score is within bounds
(define-private (is-valid-cost (cost uint))
  (and (>= cost min-score) (<= cost max-score))
)

;; Check if interruption meets SLA requirements
(define-private (meets-sla (urgency uint) (cost uint) (reversibility-score uint) (composite uint))
  (and
    (>= urgency (var-get urgency-threshold))
    (<= cost (var-get max-cost-threshold))
    (>= reversibility-score (var-get min-reversibility-score))
    (>= composite (var-get composite-sla-threshold))
  )
)

;; Update submitter statistics
(define-private (update-submitter-stats (submitter principal) (urgency uint) (cost uint) (approved bool))
  (let
    (
      (current-stats (default-to
        { total-requests: u0, approved-requests: u0, rejected-requests: u0, average-urgency: u0, average-cost: u0 }
        (map-get? submitter-stats { submitter: submitter })
      ))
      (new-total (+ (get total-requests current-stats) u1))
      (new-approved (if approved (+ (get approved-requests current-stats) u1) (get approved-requests current-stats)))
      (new-rejected (if (not approved) (+ (get rejected-requests current-stats) u1) (get rejected-requests current-stats)))
      (new-avg-urgency (/ (+ (* (get average-urgency current-stats) (get total-requests current-stats)) urgency) new-total))
      (new-avg-cost (/ (+ (* (get average-cost current-stats) (get total-requests current-stats)) cost) new-total))
    )
    (map-set submitter-stats
      { submitter: submitter }
      {
        total-requests: new-total,
        approved-requests: new-approved,
        rejected-requests: new-rejected,
        average-urgency: new-avg-urgency,
        average-cost: new-avg-cost
      }
    )
  )
)

;; Public Functions

;; Evaluate an interruption request against SLA criteria
(define-public (evaluate-interruption (urgency uint) (cost uint) (reversibility bool) (reason (string-ascii 256)))
  (let
    (
      (request-id (+ (var-get total-evaluations) u1))
      (reversibility-score (reversibility-to-score reversibility))
      (composite-score (calculate-composite-score urgency cost reversibility-score))
      (approved (meets-sla urgency cost reversibility-score composite-score))
      (submitter tx-sender)
    )
    ;; Validate input scores
    (asserts! (is-valid-urgency urgency) err-invalid-urgency)
    (asserts! (is-valid-cost cost) err-invalid-cost)
    
    ;; Store interruption request
    (map-set interruption-requests
      { request-id: request-id }
      {
        submitter: submitter,
        urgency: urgency,
        cost: cost,
        reversibility: reversibility,
        reversibility-score: reversibility-score,
        reason: reason,
        approved: approved,
        composite-score: composite-score,
        block-height: stacks-block-height,
        timestamp: stacks-block-height
      }
    )
    
    ;; Update statistics
    (var-set total-evaluations request-id)
    (if approved
      (var-set approved-count (+ (var-get approved-count) u1))
      (var-set rejected-count (+ (var-get rejected-count) u1))
    )
    
    ;; Update submitter stats
    (update-submitter-stats submitter urgency cost approved)
    
    ;; Return result
    (ok { request-id: request-id, approved: approved, composite-score: composite-score })
  )
)

;; Update urgency threshold (owner only)
(define-public (set-urgency-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-threshold max-score) err-invalid-urgency)
    (ok (var-set urgency-threshold new-threshold))
  )
)

;; Update cost threshold (owner only)
(define-public (set-cost-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-threshold max-score) err-invalid-cost)
    (ok (var-set max-cost-threshold new-threshold))
  )
)

;; Update composite SLA threshold (owner only)
(define-public (set-composite-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-threshold max-score) err-invalid-urgency)
    (ok (var-set composite-sla-threshold new-threshold))
  )
)

;; Read-only Functions

;; Get interruption request details
(define-read-only (get-request (request-id uint))
  (map-get? interruption-requests { request-id: request-id })
)

;; Get submitter statistics
(define-read-only (get-submitter-stats (submitter principal))
  (map-get? submitter-stats { submitter: submitter })
)

;; Get current SLA thresholds
(define-read-only (get-sla-thresholds)
  (ok {
    urgency-threshold: (var-get urgency-threshold),
    max-cost-threshold: (var-get max-cost-threshold),
    min-reversibility-score: (var-get min-reversibility-score),
    composite-sla-threshold: (var-get composite-sla-threshold)
  })
)

;; Get evaluation statistics
(define-read-only (get-evaluation-stats)
  (ok {
    total-evaluations: (var-get total-evaluations),
    approved-count: (var-get approved-count),
    rejected-count: (var-get rejected-count),
    approval-rate: (if (> (var-get total-evaluations) u0)
      (/ (* (var-get approved-count) u100) (var-get total-evaluations))
      u0
    )
  })
)

;; Check if a theoretical request would meet SLA
(define-read-only (check-sla-compliance (urgency uint) (cost uint) (reversibility bool))
  (let
    (
      (reversibility-score (reversibility-to-score reversibility))
      (composite-score (calculate-composite-score urgency cost reversibility-score))
    )
    (ok {
      meets-sla: (meets-sla urgency cost reversibility-score composite-score),
      composite-score: composite-score
    })
  )
)

