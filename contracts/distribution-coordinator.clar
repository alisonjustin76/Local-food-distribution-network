;; title: distribution-coordinator
;; version: 1.0.0
;; summary: Coordinates farm-to-table food distribution network
;; description: Manages farm inventory, orders, deliveries, and freshness tracking for local food distribution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-already-exists (err u202))
(define-constant err-insufficient-inventory (err u203))
(define-constant err-invalid-quantity (err u204))
(define-constant err-invalid-price (err u205))
(define-constant err-unauthorized (err u206))
(define-constant err-order-not-pending (err u207))
(define-constant err-invalid-status (err u208))
(define-constant err-delivery-conflict (err u209))

(define-constant order-status-pending "pending")
(define-constant order-status-confirmed "confirmed")
(define-constant order-status-delivered "delivered")
(define-constant order-status-cancelled "cancelled")

;; Data Variables
(define-data-var total-farms uint u0)
(define-data-var total-produce-items uint u0)
(define-data-var total-orders uint u0)
(define-data-var total-deliveries uint u0)

;; Data Maps

;; Farm registration and management
(define-map farms
  principal
  {
    farm-name: (string-ascii 50),
    location: (string-ascii 100),
    registered-at: uint,
    total-orders-received: uint,
    average-rating: uint,
    is-active: bool
  }
)

;; Produce inventory management
(define-map produce-inventory
  { farm: principal, produce-id: uint }
  {
    produce-name: (string-ascii 30),
    quantity-available: uint,
    price-per-unit: uint,
    harvest-date: uint,
    freshness-duration: uint,
    unit-type: (string-ascii 10)
  }
)

(define-map farm-produce-count principal uint)

;; Order management
(define-map orders
  uint
  {
    buyer: principal,
    farm: principal,
    produce-id: uint,
    quantity: uint,
    total-price: uint,
    order-date: uint,
    status: (string-ascii 10),
    delivery-id: (optional uint)
  }
)

(define-map buyer-order-count principal uint)

;; Delivery scheduling and tracking
(define-map deliveries
  uint
  {
    order-id: uint,
    scheduled-block: uint,
    delivery-route: (string-ascii 200),
    estimated-freshness: uint,
    actual-delivery-block: (optional uint),
    status: (string-ascii 15)
  }
)

;; Quality ratings and feedback
(define-map produce-ratings
  { buyer: principal, order-id: uint }
  {
    rating: uint,
    freshness-score: uint,
    quality-notes: (string-ascii 100),
    rated-at: uint
  }
)

;; Public Functions

;; Register a new farm
(define-public (register-farm (farm-name (string-ascii 50)) (location (string-ascii 100)))
  (let
    (
      (farm tx-sender)
      (existing-farm (map-get? farms farm))
    )
    (asserts! (is-none existing-farm) err-already-exists)
    (map-set farms farm {
      farm-name: farm-name,
      location: location,
      registered-at: block-height,
      total-orders-received: u0,
      average-rating: u0,
      is-active: true
    })
    (var-set total-farms (+ (var-get total-farms) u1))
    (ok true)
  )
)

;; Add produce to farm inventory
(define-public (add-produce 
    (produce-name (string-ascii 30))
    (quantity uint)
    (price-per-unit uint)
    (harvest-date uint)
    (freshness-duration uint)
    (unit-type (string-ascii 10)))
  (let
    (
      (farm tx-sender)
      (farm-data (unwrap! (map-get? farms farm) err-not-found))
      (produce-id (default-to u0 (map-get? farm-produce-count farm)))
    )
    (asserts! (get is-active farm-data) err-unauthorized)
    (asserts! (> quantity u0) err-invalid-quantity)
    (asserts! (> price-per-unit u0) err-invalid-price)
    
    (map-set produce-inventory
      { farm: farm, produce-id: produce-id }
      {
        produce-name: produce-name,
        quantity-available: quantity,
        price-per-unit: price-per-unit,
        harvest-date: harvest-date,
        freshness-duration: freshness-duration,
        unit-type: unit-type
      }
    )
    
    (map-set farm-produce-count farm (+ produce-id u1))
    (var-set total-produce-items (+ (var-get total-produce-items) u1))
    (ok produce-id)
  )
)

;; Update produce inventory quantity
(define-public (update-inventory (produce-id uint) (new-quantity uint))
  (let
    (
      (farm tx-sender)
      (produce-key { farm: farm, produce-id: produce-id })
      (produce-data (unwrap! (map-get? produce-inventory produce-key) err-not-found))
    )
    (map-set produce-inventory produce-key
      (merge produce-data { quantity-available: new-quantity })
    )
    (ok true)
  )
)

;; Place an order for produce
(define-public (place-order (farm principal) (produce-id uint) (quantity uint))
  (let
    (
      (buyer tx-sender)
      (produce-key { farm: farm, produce-id: produce-id })
      (produce-data (unwrap! (map-get? produce-inventory produce-key) err-not-found))
      (farm-data (unwrap! (map-get? farms farm) err-not-found))
      (order-id (var-get total-orders))
      (total-price (* quantity (get price-per-unit produce-data)))
    )
    (asserts! (get is-active farm-data) err-unauthorized)
    (asserts! (> quantity u0) err-invalid-quantity)
    (asserts! (>= (get quantity-available produce-data) quantity) err-insufficient-inventory)
    
    ;; Transfer payment to contract (escrow)
    (try! (stx-transfer? total-price buyer (as-contract tx-sender)))
    
    ;; Update inventory
    (map-set produce-inventory produce-key
      (merge produce-data { 
        quantity-available: (- (get quantity-available produce-data) quantity)
      })
    )
    
    ;; Create order
    (map-set orders order-id {
      buyer: buyer,
      farm: farm,
      produce-id: produce-id,
      quantity: quantity,
      total-price: total-price,
      order-date: block-height,
      status: order-status-pending,
      delivery-id: none
    })
    
    (var-set total-orders (+ order-id u1))
    (map-set buyer-order-count buyer (+ (default-to u0 (map-get? buyer-order-count buyer)) u1))
    
    (ok order-id)
  )
)

;; Confirm order by farm
(define-public (confirm-order (order-id uint))
  (let
    (
      (order-data (unwrap! (map-get? orders order-id) err-not-found))
      (farm tx-sender)
    )
    (asserts! (is-eq farm (get farm order-data)) err-unauthorized)
    (asserts! (is-eq (get status order-data) order-status-pending) err-order-not-pending)
    
    (map-set orders order-id
      (merge order-data { status: order-status-confirmed })
    )
    
    ;; Update farm statistics
    (match (map-get? farms farm)
      farm-data (map-set farms farm
        (merge farm-data {
          total-orders-received: (+ (get total-orders-received farm-data) u1)
        })
      )
      false
    )
    
    (ok true)
  )
)

;; Schedule delivery for an order
(define-public (schedule-delivery 
    (order-id uint)
    (scheduled-block uint)
    (delivery-route (string-ascii 200))
    (estimated-freshness uint))
  (let
    (
      (order-data (unwrap! (map-get? orders order-id) err-not-found))
      (farm tx-sender)
      (delivery-id (var-get total-deliveries))
    )
    (asserts! (is-eq farm (get farm order-data)) err-unauthorized)
    (asserts! (is-eq (get status order-data) order-status-confirmed) err-invalid-status)
    
    (map-set deliveries delivery-id {
      order-id: order-id,
      scheduled-block: scheduled-block,
      delivery-route: delivery-route,
      estimated-freshness: estimated-freshness,
      actual-delivery-block: none,
      status: "scheduled"
    })
    
    (map-set orders order-id
      (merge order-data { delivery-id: (some delivery-id) })
    )
    
    (var-set total-deliveries (+ delivery-id u1))
    (ok delivery-id)
  )
)

;; Complete delivery
(define-public (complete-delivery (delivery-id uint))
  (let
    (
      (delivery-data (unwrap! (map-get? deliveries delivery-id) err-not-found))
      (order-id (get order-id delivery-data))
      (order-data (unwrap! (map-get? orders order-id) err-not-found))
      (farm (get farm order-data))
    )
    (asserts! (is-eq tx-sender farm) err-unauthorized)
    
    ;; Update delivery status
    (map-set deliveries delivery-id
      (merge delivery-data {
        actual-delivery-block: (some block-height),
        status: "completed"
      })
    )
    
    ;; Update order status
    (map-set orders order-id
      (merge order-data { status: order-status-delivered })
    )
    
    ;; Release payment to farm
    (try! (as-contract (stx-transfer? (get total-price order-data) tx-sender farm)))
    
    (ok true)
  )
)

;; Submit rating for delivered produce
(define-public (rate-produce 
    (order-id uint)
    (rating uint)
    (freshness-score uint)
    (quality-notes (string-ascii 100)))
  (let
    (
      (buyer tx-sender)
      (order-data (unwrap! (map-get? orders order-id) err-not-found))
    )
    (asserts! (is-eq buyer (get buyer order-data)) err-unauthorized)
    (asserts! (is-eq (get status order-data) order-status-delivered) err-invalid-status)
    (asserts! (<= rating u5) err-invalid-quantity) ;; rating out of 5
    (asserts! (<= freshness-score u10) err-invalid-quantity) ;; freshness out of 10
    
    (map-set produce-ratings
      { buyer: buyer, order-id: order-id }
      {
        rating: rating,
        freshness-score: freshness-score,
        quality-notes: quality-notes,
        rated-at: block-height
      }
    )
    
    (ok true)
  )
)

;; Cancel order (only if pending)
(define-public (cancel-order (order-id uint))
  (let
    (
      (order-data (unwrap! (map-get? orders order-id) err-not-found))
      (buyer (get buyer order-data))
    )
    (asserts! (is-eq tx-sender buyer) err-unauthorized)
    (asserts! (is-eq (get status order-data) order-status-pending) err-order-not-pending)
    
    ;; Refund buyer
    (try! (as-contract (stx-transfer? (get total-price order-data) tx-sender buyer)))
    
    ;; Restore inventory
    (let
      (
        (produce-key { farm: (get farm order-data), produce-id: (get produce-id order-data) })
        (produce-data (unwrap! (map-get? produce-inventory produce-key) err-not-found))
      )
      (map-set produce-inventory produce-key
        (merge produce-data {
          quantity-available: (+ (get quantity-available produce-data) (get quantity order-data))
        })
      )
    )
    
    ;; Update order status
    (map-set orders order-id
      (merge order-data { status: order-status-cancelled })
    )
    
    (ok true)
  )
)

;; Read-Only Functions

;; Get farm information
(define-read-only (get-farm-info (farm principal))
  (ok (map-get? farms farm))
)

;; Get produce information
(define-read-only (get-produce-info (farm principal) (produce-id uint))
  (ok (map-get? produce-inventory { farm: farm, produce-id: produce-id }))
)

;; Get order information
(define-read-only (get-order-info (order-id uint))
  (ok (map-get? orders order-id))
)

;; Get delivery information
(define-read-only (get-delivery-info (delivery-id uint))
  (ok (map-get? deliveries delivery-id))
)

;; Get rating information
(define-read-only (get-rating (buyer principal) (order-id uint))
  (ok (map-get? produce-ratings { buyer: buyer, order-id: order-id }))
)

;; Get total farms count
(define-read-only (get-total-farms)
  (ok (var-get total-farms))
)

;; Get total produce items
(define-read-only (get-total-produce-items)
  (ok (var-get total-produce-items))
)

;; Get total orders
(define-read-only (get-total-orders)
  (ok (var-get total-orders))
)

;; Get total deliveries
(define-read-only (get-total-deliveries)
  (ok (var-get total-deliveries))
)

;; Get farm produce count
(define-read-only (get-farm-produce-count (farm principal))
  (ok (default-to u0 (map-get? farm-produce-count farm)))
)

;; Get buyer order count
(define-read-only (get-buyer-order-count (buyer principal))
  (ok (default-to u0 (map-get? buyer-order-count buyer)))
)

;; Check produce freshness
(define-read-only (check-freshness (farm principal) (produce-id uint))
  (match (map-get? produce-inventory { farm: farm, produce-id: produce-id })
    produce-data
      (let
        (
          (blocks-since-harvest (- block-height (get harvest-date produce-data)))
          (is-fresh (<= blocks-since-harvest (get freshness-duration produce-data)))
        )
        (ok is-fresh)
      )
    (ok false)
  )
)
