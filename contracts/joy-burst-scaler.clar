;; Joy Burst Scaler Contract
;; Spins up celebration containers when CI/CD goes green

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-invalid-celebration-id (err u201))
(define-constant err-celebration-not-found (err u202))
(define-constant err-invalid-duration (err u203))
(define-constant err-max-celebrations-reached (err u204))
(define-constant err-celebration-expired (err u205))
(define-constant err-invalid-intensity (err u206))
(define-constant err-deployment-not-found (err u207))

;; Data Variables
(define-data-var max-celebration-containers uint u5)
(define-data-var default-celebration-duration uint u600)
(define-data-var active-celebrations uint u0)
(define-data-var total-celebrations-triggered uint u0)
(define-data-var celebration-counter uint u0)

;; Data Maps
(define-map celebrations
  { celebration-id: uint }
  {
    deployment-id: (string-ascii 128),
    intensity: uint,
    start-block: uint,
    end-block: uint,
    container-count: uint,
    status: (string-ascii 32),
    triggered-by: principal,
    celebration-type: (string-ascii 64)
  }
)

(define-map deployment-events
  { deployment-id: (string-ascii 128) }
  {
    project-name: (string-ascii 128),
    success: bool,
    timestamp: uint,
    test-pass-rate: uint,
    build-duration: uint,
    triggered-celebration: bool
  }
)

(define-map celebration-containers
  { celebration-id: uint, container-index: uint }
  {
    container-type: (string-ascii 64),
    resource-allocation: uint,
    message: (string-ascii 256),
    active: bool
  }
)

(define-map user-celebration-stats
  { user: principal }
  {
    total-celebrations: uint,
    last-celebration: uint,
    celebration-streak: uint
  }
)

;; Private Functions
(define-private (calculate-intensity (pass-rate uint) (build-duration uint))
  (let
    (
      (pass-score (/ (* pass-rate u60) u100))
      (duration-score (if (< build-duration u300) u40 u20))
    )
    (+ pass-score duration-score)
  )
)

(define-private (determine-celebration-type (intensity uint))
  (if (>= intensity u80)
    "epic-celebration"
    (if (>= intensity u50)
      "standard-celebration"
      "mini-celebration"
    )
  )
)

(define-private (calculate-container-count (intensity uint))
  (if (>= intensity u80)
    u5
    (if (>= intensity u50)
      u3
      u1
    )
  )
)

;; Public Functions

;; Record deployment event
(define-public (record-deployment 
    (deployment-id (string-ascii 128))
    (project-name (string-ascii 128))
    (success bool)
    (pass-rate uint)
    (duration uint))
  (begin
    (asserts! (<= pass-rate u100) err-invalid-intensity)
    (map-set deployment-events
      { deployment-id: deployment-id }
      {
        project-name: project-name,
        success: success,
        timestamp: stacks-block-height,
        test-pass-rate: pass-rate,
        build-duration: duration,
        triggered-celebration: false
      }
    )
    (ok true)
  )
)

;; Trigger celebration for successful deployment
(define-public (trigger-celebration (deployment-id (string-ascii 128)))
  (let
    (
      (deployment (unwrap! (map-get? deployment-events { deployment-id: deployment-id }) err-deployment-not-found))
      (pass-rate (get test-pass-rate deployment))
      (duration (get build-duration deployment))
      (intensity (calculate-intensity pass-rate duration))
      (container-count (calculate-container-count intensity))
      (celebration-id (+ (var-get celebration-counter) u1))
      (celebration-type (determine-celebration-type intensity))
    )
    (asserts! (get success deployment) err-invalid-celebration-id)
    (asserts! (< (var-get active-celebrations) (var-get max-celebration-containers)) err-max-celebrations-reached)
    
    (map-set celebrations
      { celebration-id: celebration-id }
      {
        deployment-id: deployment-id,
        intensity: intensity,
        start-block: stacks-block-height,
        end-block: (+ stacks-block-height (var-get default-celebration-duration)),
        container-count: container-count,
        status: "active",
        triggered-by: tx-sender,
        celebration-type: celebration-type
      }
    )
    
    (map-set deployment-events
      { deployment-id: deployment-id }
      (merge deployment { triggered-celebration: true })
    )
    
    (var-set celebration-counter celebration-id)
    (var-set active-celebrations (+ (var-get active-celebrations) u1))
    (var-set total-celebrations-triggered (+ (var-get total-celebrations-triggered) u1))
    
    (ok celebration-id)
  )
)

;; Create celebration container
(define-public (create-celebration-container
    (celebration-id uint)
    (container-index uint)
    (container-type (string-ascii 64))
    (message (string-ascii 256)))
  (let
    (
      (celebration (unwrap! (map-get? celebrations { celebration-id: celebration-id }) err-celebration-not-found))
    )
    (asserts! (is-eq (get status celebration) "active") err-celebration-expired)
    (map-set celebration-containers
      { celebration-id: celebration-id, container-index: container-index }
      {
        container-type: container-type,
        resource-allocation: u50,
        message: message,
        active: true
      }
    )
    (ok true)
  )
)

;; End celebration and cleanup containers
(define-public (end-celebration (celebration-id uint))
  (let
    (
      (celebration (unwrap! (map-get? celebrations { celebration-id: celebration-id }) err-celebration-not-found))
    )
    (asserts! (or 
      (is-eq tx-sender contract-owner)
      (is-eq tx-sender (get triggered-by celebration))
    ) err-owner-only)
    
    (map-set celebrations
      { celebration-id: celebration-id }
      (merge celebration { status: "completed" })
    )
    
    (var-set active-celebrations (if (> (var-get active-celebrations) u0)
      (- (var-get active-celebrations) u1)
      u0
    ))
    
    (ok true)
  )
)

;; Auto-cleanup expired celebrations
(define-public (cleanup-expired-celebration (celebration-id uint))
  (let
    (
      (celebration (unwrap! (map-get? celebrations { celebration-id: celebration-id }) err-celebration-not-found))
      (end-block (get end-block celebration))
    )
    (asserts! (>= stacks-block-height end-block) err-celebration-expired)
    (asserts! (is-eq (get status celebration) "active") err-celebration-expired)
    
    (map-set celebrations
      { celebration-id: celebration-id }
      (merge celebration { status: "expired" })
    )
    
    (var-set active-celebrations (if (> (var-get active-celebrations) u0)
      (- (var-get active-celebrations) u1)
      u0
    ))
    
    (ok true)
  )
)

;; Update user celebration stats
(define-public (update-user-stats (user principal))
  (let
    (
      (current-stats (default-to 
        { total-celebrations: u0, last-celebration: u0, celebration-streak: u0 }
        (map-get? user-celebration-stats { user: user })
      ))
      (new-total (+ (get total-celebrations current-stats) u1))
      (last-block (get last-celebration current-stats))
      (streak (if (< (- stacks-block-height last-block) u1000)
        (+ (get celebration-streak current-stats) u1)
        u1
      ))
    )
    (map-set user-celebration-stats
      { user: user }
      {
        total-celebrations: new-total,
        last-celebration: stacks-block-height,
        celebration-streak: streak
      }
    )
    (ok streak)
  )
)

;; Update max celebration containers
(define-public (set-max-celebrations (new-max uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set max-celebration-containers new-max)
    (ok true)
  )
)

;; Update default celebration duration
(define-public (set-celebration-duration (new-duration uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> new-duration u0) err-invalid-duration)
    (var-set default-celebration-duration new-duration)
    (ok true)
  )
)

;; Read-only Functions

(define-read-only (get-celebration (celebration-id uint))
  (map-get? celebrations { celebration-id: celebration-id })
)

(define-read-only (get-deployment-event (deployment-id (string-ascii 128)))
  (map-get? deployment-events { deployment-id: deployment-id })
)

(define-read-only (get-celebration-container (celebration-id uint) (container-index uint))
  (map-get? celebration-containers { celebration-id: celebration-id, container-index: container-index })
)

(define-read-only (get-user-stats (user principal))
  (map-get? user-celebration-stats { user: user })
)

(define-read-only (get-active-celebrations)
  (ok (var-get active-celebrations))
)

(define-read-only (get-total-celebrations)
  (ok (var-get total-celebrations-triggered))
)

(define-read-only (get-max-celebrations)
  (ok (var-get max-celebration-containers))
)

;; title: joy-burst-scaler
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

