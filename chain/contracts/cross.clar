;; Cross-Chain Portal Contract
;; Facilitates multi-blockchain asset movements with security mechanisms

;; Constants
(define-constant ADMIN_ADDRESS tx-sender)
(define-constant ERROR_NOT_AUTHORIZED (err u100))
(define-constant ERROR_AMOUNT_INVALID (err u101))
(define-constant ERROR_PORTAL_SUSPENDED (err u102))
(define-constant ERROR_BALANCE_TOO_LOW (err u103))
(define-constant ERROR_CHAIN_NOT_SUPPORTED (err u104))
(define-constant ERROR_TRANSACTION_DUPLICATE (err u105))
(define-constant ERROR_VERIFIER_ALREADY_EXISTS (err u106))
(define-constant ERROR_NOT_A_VERIFIER (err u107))
(define-constant ERROR_APPROVALS_INSUFFICIENT (err u108))
(define-constant ERROR_INPUT_INVALID (err u109))

;; Data Variables
(define-data-var portal-suspended bool false)
(define-data-var minimum-movement-amount uint u1000000) ;; 1 STX
(define-data-var maximum-movement-amount uint u100000000000) ;; 1000 STX
(define-data-var portal-charge uint u10000) ;; 0.01 STX
(define-data-var needed-approvals uint u3)

;; Maps
(define-map permitted-blockchains uint bool)
(define-map verifiers principal bool)
(define-map completed-operations {chain-id: uint, tx-hash: (buff 32)} bool)
(define-map awaiting-movements 
  uint 
  {sender: principal, amount: uint, target-chain: uint, recipient: (buff 32), block-height: uint})
(define-map verifier-approvals {transfer-id: uint, validator: principal} bool)
(define-map movement-approval-tally uint uint)
(define-map account-holdings principal uint)

;; Data Variables for tracking
(define-data-var subsequent-movement-id uint u1)
(define-data-var aggregate-secured uint u0)

;; Initialize permitted blockchains and verifiers
(map-set permitted-blockchains u1 true) ;; Ethereum
(map-set permitted-blockchains u56 true) ;; BSC
(map-set permitted-blockchains u137 true) ;; Polygon

;; Owner functions
(define-public (register-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (asserts! (is-none (map-get? verifiers verifier)) ERROR_VERIFIER_ALREADY_EXISTS)
    (ok (map-set verifiers verifier true))))

(define-public (deregister-verifier (verifier principal))
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (asserts! (is-some (map-get? verifiers verifier)) ERROR_NOT_A_VERIFIER)
    (ok (map-delete verifiers verifier))))

(define-public (update-portal-suspension (paused bool))
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (ok (var-set portal-suspended paused))))

(define-public (update-movement-boundaries (min-amount uint) (max-amount uint))
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (asserts! (> min-amount u0) ERROR_INPUT_INVALID)
    (asserts! (> max-amount min-amount) ERROR_INPUT_INVALID)
    (asserts! (<= max-amount u1000000000000) ERROR_INPUT_INVALID) ;; Max 10,000 STX
    (var-set minimum-movement-amount min-amount)
    (ok (var-set maximum-movement-amount max-amount))))

(define-public (update-portal-charge (fee uint))
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (asserts! (<= fee u100000000) ERROR_INPUT_INVALID) ;; Max 1 STX fee
    (ok (var-set portal-charge fee))))

(define-public (update-needed-approvals (count uint))
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (asserts! (and (> count u0) (<= count u10)) ERROR_INPUT_INVALID)
    (ok (var-set needed-approvals count))))

(define-public (register-permitted-blockchain (chain-id uint))
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (asserts! (and (> chain-id u0) (<= chain-id u1000000)) ERROR_INPUT_INVALID)
    (ok (map-set permitted-blockchains chain-id true))))

;; Portal functions
(define-public (begin-movement (amount uint) (target-chain uint) (recipient (buff 32)))
  (let ((movement-id (var-get subsequent-movement-id))
        (total-amount (+ amount (var-get portal-charge))))
    (asserts! (not (var-get portal-suspended)) ERROR_PORTAL_SUSPENDED)
    (asserts! (>= amount (var-get minimum-movement-amount)) ERROR_AMOUNT_INVALID)
    (asserts! (<= amount (var-get maximum-movement-amount)) ERROR_AMOUNT_INVALID)
    (asserts! (> (len recipient) u0) ERROR_INPUT_INVALID)
    (asserts! (<= (len recipient) u32) ERROR_INPUT_INVALID)
    (asserts! (default-to false (map-get? permitted-blockchains target-chain)) ERROR_CHAIN_NOT_SUPPORTED)
    (asserts! (>= (stx-get-balance tx-sender) total-amount) ERROR_BALANCE_TOO_LOW)
    
    ;; Transfer STX to contract
    (try! (stx-transfer? total-amount tx-sender (as-contract tx-sender)))
    
    ;; Store awaiting movement
    (map-set awaiting-movements movement-id
      {sender: tx-sender, amount: amount, target-chain: target-chain, 
       recipient: recipient, block-height: block-height})
    
    ;; Update tracking variables
    (var-set subsequent-movement-id (+ movement-id u1))
    (var-set aggregate-secured (+ (var-get aggregate-secured) amount))
    
    ;; Emit event via print
    (print {event: "movement-initiated", transfer-id: movement-id, 
            sender: tx-sender, amount: amount, target-chain: target-chain})
    (ok movement-id)))

(define-public (approve-movement (transfer-id uint))
  (let ((movement-details (unwrap! (map-get? awaiting-movements transfer-id) ERROR_AMOUNT_INVALID))
        (existing-approvals (default-to u0 (map-get? movement-approval-tally transfer-id))))
    (asserts! (> transfer-id u0) ERROR_INPUT_INVALID)
    (asserts! (< transfer-id (var-get subsequent-movement-id)) ERROR_INPUT_INVALID)
    (asserts! (default-to false (map-get? verifiers tx-sender)) ERROR_NOT_A_VERIFIER)
    (asserts! (is-none (map-get? verifier-approvals {transfer-id: transfer-id, validator: tx-sender})) 
              ERROR_TRANSACTION_DUPLICATE)
    
    ;; Record verifier approval
    (map-set verifier-approvals {transfer-id: transfer-id, validator: tx-sender} true)
    (map-set movement-approval-tally transfer-id (+ existing-approvals u1))
    
    ;; Check if we have enough approvals
    (if (>= (+ existing-approvals u1) (var-get needed-approvals))
        (begin
          ;; Complete the movement
          (map-delete awaiting-movements transfer-id)
          (print {event: "movement-approved", transfer-id: transfer-id, 
                  signatures: (+ existing-approvals u1)})
          (ok true))
        (begin
          (print {event: "approval-recorded", transfer-id: transfer-id, 
                  validator: tx-sender, total-sigs: (+ existing-approvals u1)})
          (ok false)))))

(define-public (finalize-arriving-movement 
  (amount uint) (recipient principal) (source-chain uint) (tx-hash (buff 32)))
  (begin
    (asserts! (default-to false (map-get? verifiers tx-sender)) ERROR_NOT_A_VERIFIER)
    (asserts! (> amount u0) ERROR_INPUT_INVALID)
    (asserts! (<= amount u1000000000000) ERROR_INPUT_INVALID) ;; Max 10,000 STX
    (asserts! (and (> source-chain u0) (<= source-chain u1000000)) ERROR_INPUT_INVALID)
    (asserts! (> (len tx-hash) u0) ERROR_INPUT_INVALID)
    (asserts! (is-none (map-get? completed-operations {chain-id: source-chain, tx-hash: tx-hash})) 
              ERROR_TRANSACTION_DUPLICATE)
    (asserts! (>= (stx-get-balance (as-contract tx-sender)) amount) ERROR_BALANCE_TOO_LOW)
    
    ;; Mark operation as completed
    (map-set completed-operations {chain-id: source-chain, tx-hash: tx-hash} true)
    
    ;; Transfer STX to recipient
    (try! (as-contract (stx-transfer? amount tx-sender recipient)))
    
    ;; Update aggregate secured
    (var-set aggregate-secured (- (var-get aggregate-secured) amount))
    
    (print {event: "arriving-movement-finalized", recipient: recipient, 
            amount: amount, source-chain: source-chain})
    (ok true)))

(define-public (critical-extraction (amount uint))
  (begin
    (asserts! (is-eq tx-sender ADMIN_ADDRESS) ERROR_NOT_AUTHORIZED)
    (asserts! (> amount u0) ERROR_INPUT_INVALID)
    (asserts! (>= (stx-get-balance (as-contract tx-sender)) amount) ERROR_BALANCE_TOO_LOW)
    (as-contract (stx-transfer? amount tx-sender ADMIN_ADDRESS))))

;; Read-only functions
(define-read-only (fetch-movement-details (transfer-id uint))
  (map-get? awaiting-movements transfer-id))

(define-read-only (fetch-approval-tally (transfer-id uint))
  (default-to u0 (map-get? movement-approval-tally transfer-id)))

(define-read-only (check-verifier-status (address principal))
  (default-to false (map-get? verifiers address)))

(define-read-only (check-blockchain-permitted (chain-id uint))
  (default-to false (map-get? permitted-blockchains chain-id)))

(define-read-only (fetch-portal-settings)
  {bridge-paused: (var-get portal-suspended),
   min-transfer: (var-get minimum-movement-amount),
   max-transfer: (var-get maximum-movement-amount),
   bridge-fee: (var-get portal-charge),
   required-sigs: (var-get needed-approvals),
   total-locked: (var-get aggregate-secured)})

(define-read-only (check-operation-completed (chain-id uint) (tx-hash (buff 32)))
  (default-to false (map-get? completed-operations {chain-id: chain-id, tx-hash: tx-hash})))

(define-read-only (fetch-contract-holdings)
  (stx-get-balance (as-contract tx-sender)))

(define-read-only (fetch-subsequent-movement-id)
  (var-get subsequent-movement-id))

(define-read-only (check-verifier-approval (transfer-id uint) (validator principal))
  (default-to false (map-get? verifier-approvals {transfer-id: transfer-id, validator: validator})))

;; Initialization
(begin
  (map-set verifiers ADMIN_ADDRESS true)
  (print {event: "portal-deployed", owner: ADMIN_ADDRESS}))