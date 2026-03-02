;; Frustration Circuit Breaker Contract
;; Auto-reverts deployments when rage-typing is detected

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u300))
(define-constant err-deployment-not-found (err u301))
(define-constant err-invalid-frustration-level (err u302))
(define-constant err-cooldown-active (err u303))
(define-constant err-rollback-failed (err u304))
(define-constant err-invalid-threshold (err u305))
(define-constant err-deployment-already-reverted (err u306))
(define-constant err-no-previous-version (err u307))

;; Data Variables
(define-data-var frustration-threshold uint u85)
(define-data-var cooldown-period uint u1800)
(define-data-var total-rollbacks uint u0)
(define-data-var circuit-breaker-active bool true)
(define-data-var deployment-counter uint u0)

;; Data Maps
(define-map deployments
  { deployment-id: uint }
  {
    version: (string-ascii 64),
    deployer: principal,
    deployment-time: uint,
    status: (string-ascii 32),
    rollback-count: uint,
    previous-version: (optional (string-ascii 64)),
    environment: (string-ascii 32)
  }
)

(define-map frustration-metrics
  { developer: principal }
  {
    current-level: uint,
    deletion-rate: uint,
    correction-velocity: uint,
    aggressive-keypress-count: uint,
    last-measured: uint,
    peak-frustration: uint
  }
)

(define-map rollback-history
  { deployment-id: uint, rollback-index: uint }
  {
    triggered-by-frustration: bool,
    frustration-level: uint,
    rollback-time: uint,
    success: bool,
    reason: (string-ascii 256)
  }
)

(define-map developer-cooldowns
  { developer: principal }
  {
    cooldown-start: uint,
    cooldown-end: uint,
    reason: (string-ascii 128)
  }
)

(define-map circuit-breaker-stats
  { developer: principal }
  {
    total-triggers: uint,
    successful-rollbacks: uint,
    prevented-deployments: uint,
    last-trigger: uint
  }
)

;; Private Functions
(define-private (calculate-frustration-score 
    (deletion-rate uint) 
    (velocity uint) 
    (aggression uint))
  (let
    (
      (deletion-score (if (> deletion-rate u50) u35 (/ (* deletion-rate u35) u50)))
      (velocity-score (if (> velocity u80) u35 (/ (* velocity u35) u80)))
      (aggression-score (if (> aggression u20) u30 (/ (* aggression u30) u20)))
    )
    (+ (+ deletion-score velocity-score) aggression-score)
  )
)

(define-private (should-trigger-rollback (frustration-level uint))
  (and 
    (>= frustration-level (var-get frustration-threshold))
    (var-get circuit-breaker-active)
  )
)

(define-private (is-in-cooldown (developer principal))
  (match (map-get? developer-cooldowns { developer: developer })
    cooldown (>= (get cooldown-end cooldown) stacks-block-height)
    false
  )
)

;; Public Functions

;; Register new deployment
(define-public (register-deployment 
    (version (string-ascii 64))
    (environment (string-ascii 32))
    (previous-version (optional (string-ascii 64))))
  (let
    (
      (deployment-id (+ (var-get deployment-counter) u1))
    )
    (map-set deployments
      { deployment-id: deployment-id }
      {
        version: version,
        deployer: tx-sender,
        deployment-time: stacks-block-height,
        status: "active",
        rollback-count: u0,
        previous-version: previous-version,
        environment: environment
      }
    )
    (var-set deployment-counter deployment-id)
    (ok deployment-id)
  )
)

;; Update frustration metrics for developer
(define-public (update-frustration-metrics
    (developer principal)
    (deletion-rate uint)
    (velocity uint)
    (aggression uint))
  (let
    (
      (frustration-score (calculate-frustration-score deletion-rate velocity aggression))
      (current-metrics (default-to
        { current-level: u0, deletion-rate: u0, correction-velocity: u0, 
          aggressive-keypress-count: u0, last-measured: u0, peak-frustration: u0 }
        (map-get? frustration-metrics { developer: developer })
      ))
      (new-peak (if (> frustration-score (get peak-frustration current-metrics))
        frustration-score
        (get peak-frustration current-metrics)
      ))
    )
    (asserts! (<= frustration-score u100) err-invalid-frustration-level)
    (map-set frustration-metrics
      { developer: developer }
      {
        current-level: frustration-score,
        deletion-rate: deletion-rate,
        correction-velocity: velocity,
        aggressive-keypress-count: aggression,
        last-measured: stacks-block-height,
        peak-frustration: new-peak
      }
    )
    (ok frustration-score)
  )
)

;; Trigger automatic rollback based on frustration
(define-public (trigger-frustration-rollback (deployment-id uint))
  (let
    (
      (deployment (unwrap! (map-get? deployments { deployment-id: deployment-id }) err-deployment-not-found))
      (deployer (get deployer deployment))
      (metrics (unwrap! (map-get? frustration-metrics { developer: deployer }) err-deployment-not-found))
      (frustration-level (get current-level metrics))
      (rollback-count (get rollback-count deployment))
    )
    (asserts! (should-trigger-rollback frustration-level) err-invalid-frustration-level)
    (asserts! (not (is-in-cooldown deployer)) err-cooldown-active)
    (asserts! (is-eq (get status deployment) "active") err-deployment-already-reverted)
    (asserts! (is-some (get previous-version deployment)) err-no-previous-version)
    
    ;; Record rollback
    (map-set rollback-history
      { deployment-id: deployment-id, rollback-index: rollback-count }
      {
        triggered-by-frustration: true,
        frustration-level: frustration-level,
        rollback-time: stacks-block-height,
        success: true,
        reason: "Automatic rollback triggered by rage-typing detection"
      }
    )
    
    ;; Update deployment status
    (map-set deployments
      { deployment-id: deployment-id }
      (merge deployment {
        status: "reverted",
        rollback-count: (+ rollback-count u1)
      })
    )
    
    ;; Set cooldown for developer
    (map-set developer-cooldowns
      { developer: deployer }
      {
        cooldown-start: stacks-block-height,
        cooldown-end: (+ stacks-block-height (var-get cooldown-period)),
        reason: "Frustration-triggered rollback cooldown"
      }
    )
    
    ;; Update stats
    (let
      (
        (stats (default-to
          { total-triggers: u0, successful-rollbacks: u0, prevented-deployments: u0, last-trigger: u0 }
          (map-get? circuit-breaker-stats { developer: deployer })
        ))
      )
      (map-set circuit-breaker-stats
        { developer: deployer }
        {
          total-triggers: (+ (get total-triggers stats) u1),
          successful-rollbacks: (+ (get successful-rollbacks stats) u1),
          prevented-deployments: (get prevented-deployments stats),
          last-trigger: stacks-block-height
        }
      )
    )
    
    (var-set total-rollbacks (+ (var-get total-rollbacks) u1))
    (ok true)
  )
)

;; Manual rollback with reason
(define-public (manual-rollback (deployment-id uint) (reason (string-ascii 256)))
  (let
    (
      (deployment (unwrap! (map-get? deployments { deployment-id: deployment-id }) err-deployment-not-found))
      (rollback-count (get rollback-count deployment))
    )
    (asserts! (or
      (is-eq tx-sender contract-owner)
      (is-eq tx-sender (get deployer deployment))
    ) err-owner-only)
    (asserts! (is-eq (get status deployment) "active") err-deployment-already-reverted)
    (asserts! (is-some (get previous-version deployment)) err-no-previous-version)
    
    (map-set rollback-history
      { deployment-id: deployment-id, rollback-index: rollback-count }
      {
        triggered-by-frustration: false,
        frustration-level: u0,
        rollback-time: stacks-block-height,
        success: true,
        reason: reason
      }
    )
    
    (map-set deployments
      { deployment-id: deployment-id }
      (merge deployment {
        status: "reverted",
        rollback-count: (+ rollback-count u1)
      })
    )
    
    (var-set total-rollbacks (+ (var-get total-rollbacks) u1))
    (ok true)
  )
)

;; Clear developer cooldown (admin only)
(define-public (clear-cooldown (developer principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-delete developer-cooldowns { developer: developer })
    (ok true)
  )
)

;; Toggle circuit breaker
(define-public (toggle-circuit-breaker)
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set circuit-breaker-active (not (var-get circuit-breaker-active)))
    (ok (var-get circuit-breaker-active))
  )
)

;; Update frustration threshold
(define-public (set-frustration-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-threshold u100) err-invalid-threshold)
    (var-set frustration-threshold new-threshold)
    (ok true)
  )
)

;; Update cooldown period
(define-public (set-cooldown-period (new-period uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set cooldown-period new-period)
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-deployment (deployment-id uint))
  (map-get? deployments { deployment-id: deployment-id })
)

(define-read-only (get-frustration-metrics (developer principal))
  (map-get? frustration-metrics { developer: developer })
)

(define-read-only (get-rollback-history (deployment-id uint) (rollback-index uint))
  (map-get? rollback-history { deployment-id: deployment-id, rollback-index: rollback-index })
)

(define-read-only (get-developer-cooldown (developer principal))
  (map-get? developer-cooldowns { developer: developer })
)

(define-read-only (get-circuit-breaker-stats (developer principal))
  (map-get? circuit-breaker-stats { developer: developer })
)

(define-read-only (get-frustration-threshold)
  (ok (var-get frustration-threshold))
)

(define-read-only (get-total-rollbacks)
  (ok (var-get total-rollbacks))
)

(define-read-only (is-circuit-breaker-active)
  (ok (var-get circuit-breaker-active))
)

;; title: frustration-circuit-breaker
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

