;; Material Inventory Exchange Smart Contract
;; Enables companies to list, buy, and sell surplus packaging materials

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-quantity (err u103))
(define-constant err-invalid-price (err u104))
(define-constant err-insufficient-funds (err u105))
(define-constant err-listing-inactive (err u106))
(define-constant err-order-not-pending (err u107))
(define-constant err-already-confirmed (err u108))
(define-constant err-invalid-status (err u109))
(define-constant err-cannot-rate-own (err u110))
(define-constant err-invalid-rating (err u111))

;; Data Variables
(define-data-var listing-nonce uint u0)
(define-data-var order-nonce uint u0)
(define-data-var dispute-nonce uint u0)
(define-data-var platform-fee-percentage uint u2) ;; 2% platform fee

;; Data Maps

;; Material Listings
(define-map listings
  { listing-id: uint }
  {
    seller: principal,
    material-type: (string-ascii 100),
    quantity: uint,
    condition: (string-ascii 50),
    unit-price: uint,
    location: (string-ascii 100),
    status: (string-ascii 20),
    created-at: uint
  }
)

;; Orders
(define-map orders
  { order-id: uint }
  {
    listing-id: uint,
    buyer: principal,
    quantity: uint,
    total-price: uint,
    escrow-amount: uint,
    status: (string-ascii 20),
    created-at: uint,
    completed-at: (optional uint)
  }
)

;; User Profiles
(define-map user-profiles
  { user: principal }
  {
    total-transactions: uint,
    total-rating: uint,
    rating-count: uint,
    is-active: bool
  }
)

;; Disputes
(define-map disputes
  { dispute-id: uint }
  {
    order-id: uint,
    initiator: principal,
    reason: (string-ascii 500),
    status: (string-ascii 20),
    created-at: uint,
    resolved-at: (optional uint)
  }
)

;; Escrow balance tracking
(define-map escrow-balances
  { order-id: uint }
  { amount: uint }
)

;; Read-only functions

(define-read-only (get-listing (listing-id uint))
  (map-get? listings { listing-id: listing-id })
)

(define-read-only (get-order (order-id uint))
  (map-get? orders { order-id: order-id })
)

(define-read-only (get-user-profile (user principal))
  (map-get? user-profiles { user: user })
)

(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes { dispute-id: dispute-id })
)

(define-read-only (get-listing-count)
  (var-get listing-nonce)
)

(define-read-only (get-order-count)
  (var-get order-nonce)
)

(define-read-only (get-platform-fee-percentage)
  (var-get platform-fee-percentage)
)

(define-read-only (calculate-total-price (unit-price uint) (quantity uint))
  (* unit-price quantity)
)

(define-read-only (calculate-platform-fee (total-price uint))
  (/ (* total-price (var-get platform-fee-percentage)) u100)
)

(define-read-only (get-user-rating (user principal))
  (match (map-get? user-profiles { user: user })
    profile 
      (if (> (get rating-count profile) u0)
        (ok (/ (get total-rating profile) (get rating-count profile)))
        (ok u0)
      )
    (ok u0)
  )
)

;; Private functions

(define-private (initialize-user-if-new (user principal))
  (match (map-get? user-profiles { user: user })
    profile true
    (begin
      (map-set user-profiles
        { user: user }
        {
          total-transactions: u0,
          total-rating: u0,
          rating-count: u0,
          is-active: true
        }
      )
      true
    )
  )
)

;; Public functions

;; List a new material
(define-public (list-material 
    (material-type (string-ascii 100))
    (quantity uint)
    (condition (string-ascii 50))
    (unit-price uint)
    (location (string-ascii 100))
  )
  (let
    (
      (listing-id (+ (var-get listing-nonce) u1))
      (seller tx-sender)
    )
    (asserts! (> quantity u0) err-invalid-quantity)
    (asserts! (> unit-price u0) err-invalid-price)
    
    (initialize-user-if-new seller)
    
    (map-set listings
      { listing-id: listing-id }
      {
        seller: seller,
        material-type: material-type,
        quantity: quantity,
        condition: condition,
        unit-price: unit-price,
        location: location,
        status: "active",
        created-at: block-height
      }
    )
    
    (var-set listing-nonce listing-id)
    (ok listing-id)
  )
)

;; Update listing quantity
(define-public (update-listing-quantity (listing-id uint) (new-quantity uint))
  (let
    (
      (listing (unwrap! (map-get? listings { listing-id: listing-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get seller listing)) err-unauthorized)
    (asserts! (> new-quantity u0) err-invalid-quantity)
    (asserts! (is-eq (get status listing) "active") err-listing-inactive)
    
    (map-set listings
      { listing-id: listing-id }
      (merge listing { quantity: new-quantity })
    )
    (ok true)
  )
)

;; Deactivate listing
(define-public (deactivate-listing (listing-id uint))
  (let
    (
      (listing (unwrap! (map-get? listings { listing-id: listing-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get seller listing)) err-unauthorized)
    
    (map-set listings
      { listing-id: listing-id }
      (merge listing { status: "inactive" })
    )
    (ok true)
  )
)

;; Place an order with escrow
(define-public (place-order (listing-id uint) (quantity uint))
  (let
    (
      (listing (unwrap! (map-get? listings { listing-id: listing-id }) err-not-found))
      (order-id (+ (var-get order-nonce) u1))
      (buyer tx-sender)
      (total-price (calculate-total-price (get unit-price listing) quantity))
      (platform-fee (calculate-platform-fee total-price))
      (escrow-amount (+ total-price platform-fee))
    )
    (asserts! (> quantity u0) err-invalid-quantity)
    (asserts! (<= quantity (get quantity listing)) err-invalid-quantity)
    (asserts! (is-eq (get status listing) "active") err-listing-inactive)
    (asserts! (not (is-eq buyer (get seller listing))) err-unauthorized)
    
    (initialize-user-if-new buyer)
    
    ;; Transfer funds to escrow (simulated by contract holding)
    (try! (stx-transfer? escrow-amount buyer (as-contract tx-sender)))
    
    ;; Create order
    (map-set orders
      { order-id: order-id }
      {
        listing-id: listing-id,
        buyer: buyer,
        quantity: quantity,
        total-price: total-price,
        escrow-amount: escrow-amount,
        status: "pending",
        created-at: block-height,
        completed-at: none
      }
    )
    
    (map-set escrow-balances
      { order-id: order-id }
      { amount: escrow-amount }
    )
    
    ;; Update listing quantity
    (map-set listings
      { listing-id: listing-id }
      (merge listing { 
        quantity: (- (get quantity listing) quantity),
        status: (if (is-eq (- (get quantity listing) quantity) u0) "sold" "active")
      })
    )
    
    (var-set order-nonce order-id)
    (ok order-id)
  )
)

;; Confirm delivery and release escrow
(define-public (confirm-delivery (order-id uint))
  (let
    (
      (order (unwrap! (map-get? orders { order-id: order-id }) err-not-found))
      (listing (unwrap! (map-get? listings { listing-id: (get listing-id order) }) err-not-found))
      (escrow (unwrap! (map-get? escrow-balances { order-id: order-id }) err-not-found))
      (buyer (get buyer order))
      (seller (get seller listing))
      (total-price (get total-price order))
      (platform-fee (calculate-platform-fee total-price))
    )
    (asserts! (is-eq tx-sender buyer) err-unauthorized)
    (asserts! (is-eq (get status order) "pending") err-order-not-pending)
    
    ;; Release funds to seller
    (try! (as-contract (stx-transfer? total-price tx-sender seller)))
    
    ;; Transfer platform fee to contract owner
    (try! (as-contract (stx-transfer? platform-fee tx-sender contract-owner)))
    
    ;; Update order status
    (map-set orders
      { order-id: order-id }
      (merge order { 
        status: "completed",
        completed-at: (some block-height)
      })
    )
    
    ;; Clear escrow balance
    (map-delete escrow-balances { order-id: order-id })
    
    ;; Update user profiles
    (update-user-transaction-count buyer)
    (update-user-transaction-count seller)
    
    (ok true)
  )
)

;; Helper function to update transaction count
(define-private (update-user-transaction-count (user principal))
  (match (map-get? user-profiles { user: user })
    profile
      (map-set user-profiles
        { user: user }
        (merge profile { total-transactions: (+ (get total-transactions profile) u1) })
      )
    false
  )
)

;; Create a dispute
(define-public (create-dispute (order-id uint) (reason (string-ascii 500)))
  (let
    (
      (order (unwrap! (map-get? orders { order-id: order-id }) err-not-found))
      (listing (unwrap! (map-get? listings { listing-id: (get listing-id order) }) err-not-found))
      (dispute-id (+ (var-get dispute-nonce) u1))
      (initiator tx-sender)
    )
    (asserts! 
      (or (is-eq initiator (get buyer order)) (is-eq initiator (get seller listing)))
      err-unauthorized
    )
    (asserts! (is-eq (get status order) "pending") err-invalid-status)
    
    (map-set disputes
      { dispute-id: dispute-id }
      {
        order-id: order-id,
        initiator: initiator,
        reason: reason,
        status: "open",
        created-at: block-height,
        resolved-at: none
      }
    )
    
    ;; Update order status to disputed
    (map-set orders
      { order-id: order-id }
      (merge order { status: "disputed" })
    )
    
    (var-set dispute-nonce dispute-id)
    (ok dispute-id)
  )
)

;; Resolve dispute (owner only)
(define-public (resolve-dispute (dispute-id uint) (refund-to-buyer bool))
  (let
    (
      (dispute (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
      (order (unwrap! (map-get? orders { order-id: (get order-id dispute) }) err-not-found))
      (listing (unwrap! (map-get? listings { listing-id: (get listing-id order) }) err-not-found))
      (escrow (unwrap! (map-get? escrow-balances { order-id: (get order-id dispute) }) err-not-found))
      (buyer (get buyer order))
      (seller (get seller listing))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-eq (get status dispute) "open") err-invalid-status)
    
    ;; Refund to buyer or release to seller based on resolution
    (if refund-to-buyer
      (try! (as-contract (stx-transfer? (get amount escrow) tx-sender buyer)))
      (try! (as-contract (stx-transfer? (get amount escrow) tx-sender seller)))
    )
    
    ;; Update dispute status
    (map-set disputes
      { dispute-id: dispute-id }
      (merge dispute { 
        status: "resolved",
        resolved-at: (some block-height)
      })
    )
    
    ;; Update order status
    (map-set orders
      { order-id: (get order-id dispute) }
      (merge order { 
        status: (if refund-to-buyer "refunded" "completed"),
        completed-at: (some block-height)
      })
    )
    
    ;; Clear escrow
    (map-delete escrow-balances { order-id: (get order-id dispute) })
    
    (ok true)
  )
)

;; Rate a user after transaction
(define-public (rate-user (order-id uint) (rating uint))
  (let
    (
      (order (unwrap! (map-get? orders { order-id: order-id }) err-not-found))
      (listing (unwrap! (map-get? listings { listing-id: (get listing-id order) }) err-not-found))
      (buyer (get buyer order))
      (seller (get seller listing))
      (rated-user (if (is-eq tx-sender buyer) seller buyer))
    )
    (asserts! (or (is-eq tx-sender buyer) (is-eq tx-sender seller)) err-unauthorized)
    (asserts! (not (is-eq tx-sender rated-user)) err-cannot-rate-own)
    (asserts! (is-eq (get status order) "completed") err-invalid-status)
    (asserts! (and (>= rating u1) (<= rating u5)) err-invalid-rating)
    
    (match (map-get? user-profiles { user: rated-user })
      profile
        (begin
          (map-set user-profiles
            { user: rated-user }
            {
              total-transactions: (get total-transactions profile),
              total-rating: (+ (get total-rating profile) rating),
              rating-count: (+ (get rating-count profile) u1),
              is-active: (get is-active profile)
            }
          )
          (ok true)
        )
      err-not-found
    )
  )
)

;; Admin function to update platform fee
(define-public (set-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u10) err-invalid-price) ;; Max 10% fee
    (var-set platform-fee-percentage new-fee)
    (ok true)
  )
)


;; title: material-inventory-exchange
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

