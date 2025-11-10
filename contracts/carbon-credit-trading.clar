(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-insufficient-balance (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-already-verified (err u105))
(define-constant err-not-verified (err u106))
(define-constant err-expired (err u107))
(define-constant err-invalid-price (err u108))
(define-constant err-certificate-not-found (err u109))
(define-constant err-already-staked (err u110))
(define-constant err-not-staked (err u111))
(define-constant err-insufficient-staked (err u112))
(define-constant err-order-not-found (err u113))
(define-constant err-order-already-filled (err u114))
(define-constant err-cannot-fill-own-order (err u115))
(define-constant err-insufficient-order-amount (err u116))
(define-constant err-subscription-not-found (err u117))
(define-constant err-subscription-paused (err u118))
(define-constant err-subscription-not-due (err u119))
(define-constant err-invalid-interval (err u120))

(define-fungible-token carbon-credit)

(define-map carbon-projects
  { project-id: uint }
  {
    owner: principal,
    name: (string-ascii 50),
    location: (string-ascii 50),
    project-type: (string-ascii 30),
    total-credits: uint,
    available-credits: uint,
    price-per-credit: uint,
    verified: bool,
    created-at: uint
  }
)

(define-map project-verifiers
  { verifier: principal }
  { authorized: bool }
)

(define-map project-settings
  { project-id: uint }
  { paused: bool }
)

(define-map user-portfolios
  { user: principal }
  {
    total-credits: uint,
    total-offset: uint,
    projects-supported: uint
  }
)

(define-map credit-transactions
  { tx-id: uint }
  {
    buyer: principal,
    seller: principal,
    project-id: uint,
    amount: uint,
    price: uint,
    timestamp: uint,
    transaction-type: (string-ascii 20)
  }
)

(define-map retirement-certificates
  { certificate-id: uint }
  {
    holder: principal,
    amount: uint,
    retired-at: uint,
    project-id: uint,
    project-name: (string-ascii 50),
    project-location: (string-ascii 50),
    certificate-hash: (buff 32),
    valid: bool
  }
)

(define-map staking-positions
  { staker: principal }
  {
    amount-staked: uint,
    staked-at: uint,
    last-reward-claim: uint,
    total-rewards-earned: uint
  }
)

(define-map market-orders
  { order-id: uint }
  {
    creator: principal,
    order-type: (string-ascii 4),
    amount: uint,
    price-per-credit: uint,
    filled-amount: uint,
    created-at: uint,
    expires-at: uint,
    active: bool
  }
)

(define-map recurring-subscriptions
  { subscriber: principal }
  {
    amount-per-cycle: uint,
    interval-blocks: uint,
    last-execution: uint,
    next-execution: uint,
    total-executions: uint,
    total-offset: uint,
    active: bool,
    auto-certificate: bool
  }
)

(define-data-var next-project-id uint u1)
(define-data-var next-tx-id uint u1)
(define-data-var next-certificate-id uint u1)
(define-data-var next-order-id uint u1)
(define-data-var platform-fee-rate uint u250)
(define-data-var total-staked-credits uint u0)
(define-data-var staking-reward-rate uint u500)
(define-data-var staking-reward-pool uint u0)

(define-public (register-project (name (string-ascii 50)) (location (string-ascii 50)) (project-type (string-ascii 30)) (total-credits uint) (price-per-credit uint))
  (let ((project-id (var-get next-project-id)))
    (asserts! (> total-credits u0) err-invalid-amount)
    (asserts! (> price-per-credit u0) err-invalid-price)
    (map-set carbon-projects
      { project-id: project-id }
      {
        owner: tx-sender,
        name: name,
        location: location,
        project-type: project-type,
        total-credits: total-credits,
        available-credits: total-credits,
        price-per-credit: price-per-credit,
        verified: false,
        created-at: stacks-block-height
      }
    )
    (var-set next-project-id (+ project-id u1))
    (ok project-id)
  )
)

(define-public (authorize-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (map-set project-verifiers { verifier: verifier } { authorized: true })
    (ok true)
  )
)

(define-public (verify-project (project-id uint))
  (let ((verifier-data (map-get? project-verifiers { verifier: tx-sender })))
    (asserts! (is-some verifier-data) err-unauthorized)
    (asserts! (get authorized (unwrap-panic verifier-data)) err-unauthorized)
    (match (map-get? carbon-projects { project-id: project-id })
      project-data
      (begin
        (asserts! (not (get verified project-data)) err-already-verified)
        (map-set carbon-projects
          { project-id: project-id }
          (merge project-data { verified: true })
        )
        (try! (ft-mint? carbon-credit (get total-credits project-data) (get owner project-data)))
        (ok true)
      )
      err-not-found
    )
  )
)

(define-public (buy-credits (project-id uint) (amount uint))
  (match (map-get? carbon-projects { project-id: project-id })
    project-data
    (let (
      (is-paused (match (map-get? project-settings { project-id: project-id }) settings (get paused settings) false))
      (total-cost (* amount (get price-per-credit project-data)))
      (platform-fee (/ (* total-cost (var-get platform-fee-rate)) u10000))
      (seller-amount (- total-cost platform-fee))
      (tx-id (var-get next-tx-id))
    )
      (asserts! (get verified project-data) err-not-verified)
      (asserts! (not is-paused) err-unauthorized)
      (asserts! (> amount u0) err-invalid-amount)
      (asserts! (>= (get available-credits project-data) amount) err-insufficient-balance)
      
      (try! (stx-transfer? total-cost tx-sender (get owner project-data)))
      (try! (ft-transfer? carbon-credit amount (get owner project-data) tx-sender))
      
      (var-set staking-reward-pool (+ (var-get staking-reward-pool) platform-fee))
      
      (map-set carbon-projects
        { project-id: project-id }
        (merge project-data { available-credits: (- (get available-credits project-data) amount) })
      )
      
      (map-set credit-transactions
        { tx-id: tx-id }
        {
          buyer: tx-sender,
          seller: (get owner project-data),
          project-id: project-id,
          amount: amount,
          price: (get price-per-credit project-data),
          timestamp: stacks-block-height,
          transaction-type: "purchase"
        }
      )
      
      (update-user-portfolio tx-sender amount project-id)
      (var-set next-tx-id (+ tx-id u1))
      (ok tx-id)
    )
    err-not-found
  )
)

(define-public (set-project-paused (project-id uint) (paused bool))
  (match (map-get? carbon-projects { project-id: project-id })
    project-data
    (begin
      (asserts! (is-eq tx-sender (get owner project-data)) err-unauthorized)
      (map-set project-settings { project-id: project-id } { paused: paused })
      (ok paused)
    )
    err-not-found
  )
)

(define-read-only (is-project-paused (project-id uint))
  (match (map-get? project-settings { project-id: project-id })
    settings (get paused settings)
    false
  )
)

(define-public (offset-credits (amount uint))
  (let ((user-balance (ft-get-balance carbon-credit tx-sender)))
    (asserts! (>= user-balance amount) err-insufficient-balance)
    (asserts! (> amount u0) err-invalid-amount)
    
    (try! (ft-burn? carbon-credit amount tx-sender))
    
    (let ((tx-id (var-get next-tx-id)))
      (map-set credit-transactions
        { tx-id: tx-id }
        {
          buyer: tx-sender,
          seller: tx-sender,
          project-id: u0,
          amount: amount,
          price: u0,
          timestamp: stacks-block-height,
          transaction-type: "offset"
        }
      )
      
      (match (map-get? user-portfolios { user: tx-sender })
        portfolio
        (map-set user-portfolios
          { user: tx-sender }
          (merge portfolio { total-offset: (+ (get total-offset portfolio) amount) })
        )
        (map-set user-portfolios
          { user: tx-sender }
          { total-credits: u0, total-offset: amount, projects-supported: u0 }
        )
      )
      
      (var-set next-tx-id (+ tx-id u1))
      (ok tx-id)
    )
  )
)

(define-public (offset-credits-with-certificate (amount uint) (project-id uint))
  (let (
    (user-balance (ft-get-balance carbon-credit tx-sender))
    (certificate-id (var-get next-certificate-id))
  )
    (asserts! (>= user-balance amount) err-insufficient-balance)
    (asserts! (> amount u0) err-invalid-amount)
    
    (match (map-get? carbon-projects { project-id: project-id })
      project-data
      (let (
        (cert-hash (keccak256 (concat (concat (unwrap-panic (to-consensus-buff? tx-sender)) (unwrap-panic (to-consensus-buff? amount))) (unwrap-panic (to-consensus-buff? stacks-block-height)))))
      )
        (try! (ft-burn? carbon-credit amount tx-sender))
        
        (map-set retirement-certificates
          { certificate-id: certificate-id }
          {
            holder: tx-sender,
            amount: amount,
            retired-at: stacks-block-height,
            project-id: project-id,
            project-name: (get name project-data),
            project-location: (get location project-data),
            certificate-hash: cert-hash,
            valid: true
          }
        )
        
        (let ((tx-id (var-get next-tx-id)))
          (map-set credit-transactions
            { tx-id: tx-id }
            {
              buyer: tx-sender,
              seller: tx-sender,
              project-id: project-id,
              amount: amount,
              price: u0,
              timestamp: stacks-block-height,
              transaction-type: "certified-offset"
            }
          )
          
          (match (map-get? user-portfolios { user: tx-sender })
            portfolio
            (map-set user-portfolios
              { user: tx-sender }
              (merge portfolio { total-offset: (+ (get total-offset portfolio) amount) })
            )
            (map-set user-portfolios
              { user: tx-sender }
              { total-credits: u0, total-offset: amount, projects-supported: u0 }
            )
          )
          
          (var-set next-tx-id (+ tx-id u1))
          (var-set next-certificate-id (+ certificate-id u1))
          (ok certificate-id)
        )
      )
      err-not-found
    )
  )
)

(define-public (transfer-credits (recipient principal) (amount uint))
  (begin
    (asserts! (> amount u0) err-invalid-amount)
    (try! (ft-transfer? carbon-credit amount tx-sender recipient))
    
    (let ((tx-id (var-get next-tx-id)))
      (map-set credit-transactions
        { tx-id: tx-id }
        {
          buyer: recipient,
          seller: tx-sender,
          project-id: u0,
          amount: amount,
          price: u0,
          timestamp: stacks-block-height,
          transaction-type: "transfer"
        }
      )
      (var-set next-tx-id (+ tx-id u1))
      (ok tx-id)
    )
  )
)

(define-public (update-project-price (project-id uint) (new-price uint))
  (match (map-get? carbon-projects { project-id: project-id })
    project-data
    (begin
      (asserts! (is-eq tx-sender (get owner project-data)) err-unauthorized)
      (asserts! (> new-price u0) err-invalid-price)
      (map-set carbon-projects
        { project-id: project-id }
        (merge project-data { price-per-credit: new-price })
      )
      (ok true)
    )
    err-not-found
  )
)

(define-private (update-user-portfolio (user principal) (credits uint) (project-id uint))
  (match (map-get? user-portfolios { user: user })
    portfolio
    (map-set user-portfolios
      { user: user }
      {
        total-credits: (+ (get total-credits portfolio) credits),
        total-offset: (get total-offset portfolio),
        projects-supported: (+ (get projects-supported portfolio) u1)
      }
    )
    (map-set user-portfolios
      { user: user }
      { total-credits: credits, total-offset: u0, projects-supported: u1 }
    )
  )
)

(define-read-only (get-project (project-id uint))
  (map-get? carbon-projects { project-id: project-id })
)

(define-read-only (get-user-portfolio (user principal))
  (map-get? user-portfolios { user: user })
)

(define-read-only (get-transaction (tx-id uint))
  (map-get? credit-transactions { tx-id: tx-id })
)

(define-read-only (get-credit-balance (user principal))
  (ft-get-balance carbon-credit user)
)

(define-read-only (get-total-supply)
  (ft-get-supply carbon-credit)
)

(define-read-only (is-verifier (verifier principal))
  (match (map-get? project-verifiers { verifier: verifier })
    verifier-data (get authorized verifier-data)
    false
  )
)

(define-read-only (get-platform-fee-rate)
  (var-get platform-fee-rate)
)

(define-public (set-platform-fee-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-rate u1000) err-invalid-amount)
    (var-set platform-fee-rate new-rate)
    (ok true)
  )
)

(define-public (invalidate-certificate (certificate-id uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (match (map-get? retirement-certificates { certificate-id: certificate-id })
      cert-data
      (begin
        (map-set retirement-certificates
          { certificate-id: certificate-id }
          (merge cert-data { valid: false })
        )
        (ok true)
      )
      err-certificate-not-found
    )
  )
)

(define-read-only (get-certificate (certificate-id uint))
  (map-get? retirement-certificates { certificate-id: certificate-id })
)

(define-read-only (verify-certificate (certificate-id uint) (expected-hash (buff 32)))
  (match (map-get? retirement-certificates { certificate-id: certificate-id })
    cert-data
    (and 
      (get valid cert-data)
      (is-eq (get certificate-hash cert-data) expected-hash)
    )
    false
  )
)

(define-public (stake-credits (amount uint))
  (let ((current-balance (ft-get-balance carbon-credit tx-sender)))
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= current-balance amount) err-insufficient-balance)
    
    (match (map-get? staking-positions { staker: tx-sender })
      existing-position
      (begin
        (try! (ft-transfer? carbon-credit amount tx-sender (as-contract tx-sender)))
        (map-set staking-positions
          { staker: tx-sender }
          {
            amount-staked: (+ (get amount-staked existing-position) amount),
            staked-at: (get staked-at existing-position),
            last-reward-claim: (get last-reward-claim existing-position),
            total-rewards-earned: (get total-rewards-earned existing-position)
          }
        )
        (var-set total-staked-credits (+ (var-get total-staked-credits) amount))
        (ok true)
      )
      (begin
        (try! (ft-transfer? carbon-credit amount tx-sender (as-contract tx-sender)))
        (map-set staking-positions
          { staker: tx-sender }
          {
            amount-staked: amount,
            staked-at: stacks-block-height,
            last-reward-claim: stacks-block-height,
            total-rewards-earned: u0
          }
        )
        (var-set total-staked-credits (+ (var-get total-staked-credits) amount))
        (ok true)
      )
    )
  )
)

(define-public (unstake-credits (amount uint))
  (match (map-get? staking-positions { staker: tx-sender })
    position
    (let ((staked-amount (get amount-staked position)))
      (asserts! (> amount u0) err-invalid-amount)
      (asserts! (>= staked-amount amount) err-insufficient-staked)
      
      (try! (as-contract (ft-transfer? carbon-credit amount tx-sender tx-sender)))
      
      (if (is-eq amount staked-amount)
        (map-delete staking-positions { staker: tx-sender })
        (map-set staking-positions
          { staker: tx-sender }
          (merge position { amount-staked: (- staked-amount amount) })
        )
      )
      
      (var-set total-staked-credits (- (var-get total-staked-credits) amount))
      (ok true)
    )
    err-not-staked
  )
)

(define-public (claim-staking-rewards)
  (match (map-get? staking-positions { staker: tx-sender })
    position
    (let (
      (blocks-since-claim (- stacks-block-height (get last-reward-claim position)))
      (staked-amount (get amount-staked position))
      (reward-amount (/ (* (* staked-amount blocks-since-claim) (var-get staking-reward-rate)) u1000000))
      (available-rewards (var-get staking-reward-pool))
    )
      (asserts! (> reward-amount u0) err-invalid-amount)
      (asserts! (>= available-rewards reward-amount) err-insufficient-balance)
      
      (try! (as-contract (stx-transfer? reward-amount tx-sender tx-sender)))
      
      (map-set staking-positions
        { staker: tx-sender }
        (merge position {
          last-reward-claim: stacks-block-height,
          total-rewards-earned: (+ (get total-rewards-earned position) reward-amount)
        })
      )
      
      (var-set staking-reward-pool (- available-rewards reward-amount))
      (ok reward-amount)
    )
    err-not-staked
  )
)

(define-public (set-staking-reward-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-rate u10000) err-invalid-amount)
    (var-set staking-reward-rate new-rate)
    (ok true)
  )
)

(define-read-only (get-staking-position (staker principal))
  (map-get? staking-positions { staker: staker })
)

(define-read-only (calculate-pending-rewards (staker principal))
  (match (map-get? staking-positions { staker: staker })
    position
    (let (
      (blocks-since-claim (- stacks-block-height (get last-reward-claim position)))
      (staked-amount (get amount-staked position))
    )
      (/ (* (* staked-amount blocks-since-claim) (var-get staking-reward-rate)) u1000000)
    )
    u0
  )
)

(define-read-only (get-staking-stats)
  {
    total-staked: (var-get total-staked-credits),
    reward-pool: (var-get staking-reward-pool),
    reward-rate: (var-get staking-reward-rate)
  }
)

(define-public (create-buy-order (amount uint) (price-per-credit uint) (expires-in-blocks uint))
  (let ((order-id (var-get next-order-id)))
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> price-per-credit u0) err-invalid-price)
    (asserts! (> expires-in-blocks u0) err-invalid-amount)
    
    (let ((total-cost (* amount price-per-credit)))
      (try! (stx-transfer? total-cost tx-sender (as-contract tx-sender)))
      
      (map-set market-orders
        { order-id: order-id }
        {
          creator: tx-sender,
          order-type: "buy",
          amount: amount,
          price-per-credit: price-per-credit,
          filled-amount: u0,
          created-at: stacks-block-height,
          expires-at: (+ stacks-block-height expires-in-blocks),
          active: true
        }
      )
      
      (var-set next-order-id (+ order-id u1))
      (ok order-id)
    )
  )
)

(define-public (create-sell-order (amount uint) (price-per-credit uint) (expires-in-blocks uint))
  (let ((order-id (var-get next-order-id)))
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> price-per-credit u0) err-invalid-price)
    (asserts! (> expires-in-blocks u0) err-invalid-amount)
    (asserts! (>= (ft-get-balance carbon-credit tx-sender) amount) err-insufficient-balance)
    
    (try! (ft-transfer? carbon-credit amount tx-sender (as-contract tx-sender)))
    
    (map-set market-orders
      { order-id: order-id }
      {
        creator: tx-sender,
        order-type: "sell",
        amount: amount,
        price-per-credit: price-per-credit,
        filled-amount: u0,
        created-at: stacks-block-height,
        expires-at: (+ stacks-block-height expires-in-blocks),
        active: true
      }
    )
    
    (var-set next-order-id (+ order-id u1))
    (ok order-id)
  )
)

(define-public (fill-buy-order (order-id uint) (fill-amount uint))
  (match (map-get? market-orders { order-id: order-id })
    order-data
    (let (
      (remaining-amount (- (get amount order-data) (get filled-amount order-data)))
      (total-cost (* fill-amount (get price-per-credit order-data)))
      (platform-fee (/ (* total-cost (var-get platform-fee-rate)) u10000))
      (seller-amount (- total-cost platform-fee))
      (tx-id (var-get next-tx-id))
    )
      (asserts! (is-eq (get order-type order-data) "buy") err-unauthorized)
      (asserts! (get active order-data) err-order-already-filled)
      (asserts! (< stacks-block-height (get expires-at order-data)) err-expired)
      (asserts! (not (is-eq tx-sender (get creator order-data))) err-cannot-fill-own-order)
      (asserts! (> fill-amount u0) err-invalid-amount)
      (asserts! (>= remaining-amount fill-amount) err-insufficient-order-amount)
      (asserts! (>= (ft-get-balance carbon-credit tx-sender) fill-amount) err-insufficient-balance)
      
      (try! (ft-transfer? carbon-credit fill-amount tx-sender (get creator order-data)))
      (try! (as-contract (stx-transfer? seller-amount tx-sender tx-sender)))
      
      (var-set staking-reward-pool (+ (var-get staking-reward-pool) platform-fee))
      
      (let ((new-filled-amount (+ (get filled-amount order-data) fill-amount)))
        (if (is-eq new-filled-amount (get amount order-data))
          (map-set market-orders
            { order-id: order-id }
            (merge order-data { filled-amount: new-filled-amount, active: false })
          )
          (map-set market-orders
            { order-id: order-id }
            (merge order-data { filled-amount: new-filled-amount })
          )
        )
      )
      
      (map-set credit-transactions
        { tx-id: tx-id }
        {
          buyer: (get creator order-data),
          seller: tx-sender,
          project-id: u0,
          amount: fill-amount,
          price: (get price-per-credit order-data),
          timestamp: stacks-block-height,
          transaction-type: "market-buy"
        }
      )
      
      (var-set next-tx-id (+ tx-id u1))
      (ok tx-id)
    )
    err-order-not-found
  )
)

(define-public (fill-sell-order (order-id uint) (fill-amount uint))
  (match (map-get? market-orders { order-id: order-id })
    order-data
    (let (
      (remaining-amount (- (get amount order-data) (get filled-amount order-data)))
      (total-cost (* fill-amount (get price-per-credit order-data)))
      (platform-fee (/ (* total-cost (var-get platform-fee-rate)) u10000))
      (seller-amount (- total-cost platform-fee))
      (tx-id (var-get next-tx-id))
    )
      (asserts! (is-eq (get order-type order-data) "sell") err-unauthorized)
      (asserts! (get active order-data) err-order-already-filled)
      (asserts! (< stacks-block-height (get expires-at order-data)) err-expired)
      (asserts! (not (is-eq tx-sender (get creator order-data))) err-cannot-fill-own-order)
      (asserts! (> fill-amount u0) err-invalid-amount)
      (asserts! (>= remaining-amount fill-amount) err-insufficient-order-amount)
      
      (try! (stx-transfer? total-cost tx-sender (get creator order-data)))
      (try! (as-contract (ft-transfer? carbon-credit fill-amount tx-sender tx-sender)))
      
      (var-set staking-reward-pool (+ (var-get staking-reward-pool) platform-fee))
      
      (let ((new-filled-amount (+ (get filled-amount order-data) fill-amount)))
        (if (is-eq new-filled-amount (get amount order-data))
          (map-set market-orders
            { order-id: order-id }
            (merge order-data { filled-amount: new-filled-amount, active: false })
          )
          (map-set market-orders
            { order-id: order-id }
            (merge order-data { filled-amount: new-filled-amount })
          )
        )
      )
      
      (map-set credit-transactions
        { tx-id: tx-id }
        {
          buyer: tx-sender,
          seller: (get creator order-data),
          project-id: u0,
          amount: fill-amount,
          price: (get price-per-credit order-data),
          timestamp: stacks-block-height,
          transaction-type: "market-sell"
        }
      )
      
      (var-set next-tx-id (+ tx-id u1))
      (ok tx-id)
    )
    err-order-not-found
  )
)

(define-public (cancel-order (order-id uint))
  (match (map-get? market-orders { order-id: order-id })
    order-data
    (let ((remaining-amount (- (get amount order-data) (get filled-amount order-data))))
      (asserts! (is-eq tx-sender (get creator order-data)) err-unauthorized)
      (asserts! (get active order-data) err-order-already-filled)
      
      (if (is-eq (get order-type order-data) "buy")
        (try! (as-contract (stx-transfer? (* remaining-amount (get price-per-credit order-data)) tx-sender tx-sender)))
        (try! (as-contract (ft-transfer? carbon-credit remaining-amount tx-sender tx-sender)))
      )
      
      (map-set market-orders
        { order-id: order-id }
        (merge order-data { active: false })
      )
      
      (ok true)
    )
    err-order-not-found
  )
)

(define-read-only (get-order (order-id uint))
  (map-get? market-orders { order-id: order-id })
)

(define-read-only (get-order-remaining-amount (order-id uint))
  (match (map-get? market-orders { order-id: order-id })
    order-data (- (get amount order-data) (get filled-amount order-data))
    u0
  )
)

(define-read-only (is-order-active (order-id uint))
  (match (map-get? market-orders { order-id: order-id })
    order-data
    (and
      (get active order-data)
      (< stacks-block-height (get expires-at order-data))
      (> (- (get amount order-data) (get filled-amount order-data)) u0)
    )
    false
  )
)

(define-public (create-subscription (amount-per-cycle uint) (interval-blocks uint) (auto-certificate bool))
  (begin
    (asserts! (> amount-per-cycle u0) err-invalid-amount)
    (asserts! (>= interval-blocks u144) err-invalid-interval)
    
    (map-set recurring-subscriptions
      { subscriber: tx-sender }
      {
        amount-per-cycle: amount-per-cycle,
        interval-blocks: interval-blocks,
        last-execution: u0,
        next-execution: (+ stacks-block-height interval-blocks),
        total-executions: u0,
        total-offset: u0,
        active: true,
        auto-certificate: auto-certificate
      }
    )
    
    (ok true)
  )
)

(define-public (execute-subscription (subscriber principal))
  (match (map-get? recurring-subscriptions { subscriber: subscriber })
    subscription
    (let (
      (amount (get amount-per-cycle subscription))
      (user-balance (ft-get-balance carbon-credit subscriber))
    )
      (asserts! (get active subscription) err-subscription-paused)
      (asserts! (>= stacks-block-height (get next-execution subscription)) err-subscription-not-due)
      (asserts! (>= user-balance amount) err-insufficient-balance)
      
      (if (get auto-certificate subscription)
        (begin
          (try! (ft-burn? carbon-credit amount subscriber))
          
          (let (
            (certificate-id (var-get next-certificate-id))
            (cert-hash (keccak256 (concat (concat (unwrap-panic (to-consensus-buff? subscriber)) (unwrap-panic (to-consensus-buff? amount))) (unwrap-panic (to-consensus-buff? stacks-block-height)))))
          )
            (map-set retirement-certificates
              { certificate-id: certificate-id }
              {
                holder: subscriber,
                amount: amount,
                retired-at: stacks-block-height,
                project-id: u0,
                project-name: "Subscription Offset",
                project-location: "Auto-Generated",
                certificate-hash: cert-hash,
                valid: true
              }
            )
            (var-set next-certificate-id (+ certificate-id u1))
          )
        )
        (try! (ft-burn? carbon-credit amount subscriber))
      )
      
      (let ((tx-id (var-get next-tx-id)))
        (map-set credit-transactions
          { tx-id: tx-id }
          {
            buyer: subscriber,
            seller: subscriber,
            project-id: u0,
            amount: amount,
            price: u0,
            timestamp: stacks-block-height,
            transaction-type: "subscription"
          }
        )
        (var-set next-tx-id (+ tx-id u1))
      )
      
      (match (map-get? user-portfolios { user: subscriber })
        portfolio
        (map-set user-portfolios
          { user: subscriber }
          (merge portfolio { total-offset: (+ (get total-offset portfolio) amount) })
        )
        (map-set user-portfolios
          { user: subscriber }
          { total-credits: u0, total-offset: amount, projects-supported: u0 }
        )
      )
      
      (map-set recurring-subscriptions
        { subscriber: subscriber }
        (merge subscription {
          last-execution: stacks-block-height,
          next-execution: (+ stacks-block-height (get interval-blocks subscription)),
          total-executions: (+ (get total-executions subscription) u1),
          total-offset: (+ (get total-offset subscription) amount)
        })
      )
      
      (ok true)
    )
    err-subscription-not-found
  )
)

(define-public (update-subscription (amount-per-cycle uint) (interval-blocks uint) (auto-certificate bool))
  (match (map-get? recurring-subscriptions { subscriber: tx-sender })
    subscription
    (begin
      (asserts! (> amount-per-cycle u0) err-invalid-amount)
      (asserts! (>= interval-blocks u144) err-invalid-interval)
      
      (map-set recurring-subscriptions
        { subscriber: tx-sender }
        (merge subscription {
          amount-per-cycle: amount-per-cycle,
          interval-blocks: interval-blocks,
          auto-certificate: auto-certificate
        })
      )
      
      (ok true)
    )
    err-subscription-not-found
  )
)

(define-public (pause-subscription)
  (match (map-get? recurring-subscriptions { subscriber: tx-sender })
    subscription
    (begin
      (map-set recurring-subscriptions
        { subscriber: tx-sender }
        (merge subscription { active: false })
      )
      (ok true)
    )
    err-subscription-not-found
  )
)

(define-public (resume-subscription)
  (match (map-get? recurring-subscriptions { subscriber: tx-sender })
    subscription
    (begin
      (map-set recurring-subscriptions
        { subscriber: tx-sender }
        (merge subscription {
          active: true,
          next-execution: (+ stacks-block-height (get interval-blocks subscription))
        })
      )
      (ok true)
    )
    err-subscription-not-found
  )
)

(define-public (cancel-subscription)
  (match (map-get? recurring-subscriptions { subscriber: tx-sender })
    subscription
    (begin
      (map-delete recurring-subscriptions { subscriber: tx-sender })
      (ok true)
    )
    err-subscription-not-found
  )
)

(define-read-only (get-subscription (subscriber principal))
  (map-get? recurring-subscriptions { subscriber: subscriber })
)

(define-read-only (is-subscription-due (subscriber principal))
  (match (map-get? recurring-subscriptions { subscriber: subscriber })
    subscription
    (and
      (get active subscription)
      (>= stacks-block-height (get next-execution subscription))
    )
    false
  )
)

(define-read-only (get-blocks-until-next-execution (subscriber principal))
  (match (map-get? recurring-subscriptions { subscriber: subscriber })
    subscription
    (if (>= stacks-block-height (get next-execution subscription))
      u0
      (- (get next-execution subscription) stacks-block-height)
    )
    u0
  )
)
