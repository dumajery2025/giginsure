;; Giginsure Insurance Pool Contract
;; Core insurance functionality for gig worker risk pooling and claims processing

;; Error constants
(define-constant err-owner-only (err u100))
(define-constant err-not-member (err u101))
(define-constant err-already-member (err u102))
(define-constant err-insufficient-funds (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-claim-not-found (err u105))
(define-constant err-claim-expired (err u106))
(define-constant err-already-voted (err u107))
(define-constant err-coverage-exceeded (err u108))
(define-constant err-premium-overdue (err u109))
(define-constant err-invalid-coverage-tier (err u110))

;; Coverage tier constants
(define-constant tier-bronze u1)
(define-constant tier-silver u2)
(define-constant tier-gold u3)
(define-constant tier-platinum u4)

;; Premium amounts per tier (in microSTX)
(define-constant premium-bronze u5000000)   ;; 5 STX per month
(define-constant premium-silver u10000000)  ;; 10 STX per month
(define-constant premium-gold u20000000)    ;; 20 STX per month
(define-constant premium-platinum u40000000) ;; 40 STX per month

;; Coverage limits per tier
(define-constant coverage-bronze u50000000)    ;; 50 STX max claim
(define-constant coverage-silver u100000000)   ;; 100 STX max claim
(define-constant coverage-gold u200000000)     ;; 200 STX max claim
(define-constant coverage-platinum u500000000) ;; 500 STX max claim

;; System constants
(define-constant blocks-per-month u4320)     ;; Approximately 30 days
(define-constant voting-period u1008)       ;; 7 days for claim voting
(define-constant min-votes-required u3)     ;; Minimum votes for claim approval
(define-constant approval-threshold u66)    ;; 66% approval needed

;; Data variables
(define-data-var contract-owner principal tx-sender)
(define-data-var total-pool-balance uint u0)
(define-data-var total-members uint u0)
(define-data-var next-claim-id uint u1)
(define-data-var emergency-pause bool false)

;; Member data structure
(define-map members principal {
    coverage-tier: uint,
    premium-paid-until: uint,
    total-premiums-paid: uint,
    claims-submitted: uint,
    claims-approved: uint,
    reputation-score: uint,
    join-date: uint,
    last-premium-payment: uint,
    annual-coverage-used: uint,
    member-status: (string-ascii 20)
})

;; Claims data structure
(define-map claims uint {
    claimant: principal,
    claim-type: (string-ascii 50),
    amount-requested: uint,
    description: (string-ascii 500),
    evidence-hash: (string-ascii 64),
    submission-date: uint,
    voting-deadline: uint,
    votes-for: uint,
    votes-against: uint,
    total-voters: uint,
    status: (string-ascii 20),
    resolution-date: (optional uint),
    payout-amount: uint
})

;; Member votes on claims
(define-map claim-votes { claim-id: uint, voter: principal } {
    vote: bool,
    voting-power: uint,
    vote-timestamp: uint
})

;; Premium payment history
(define-map premium-payments { member: principal, payment-id: uint } {
    amount: uint,
    payment-date: uint,
    coverage-period: uint,
    tier: uint
})

;; Pool statistics
(define-map pool-stats (string-ascii 20) uint)

;; Authorization check
(define-read-only (is-contract-owner)
    (is-eq tx-sender (var-get contract-owner))
)

;; Check if address is a member in good standing
(define-read-only (is-active-member (member principal))
    (match (map-get? members member)
        member-data
            (and (> (get premium-paid-until member-data) stacks-block-height)
                 (is-eq (get member-status member-data) "active"))
        false
    )
)

;; Get premium amount for coverage tier
(define-read-only (get-tier-premium (tier uint))
    (if (is-eq tier tier-bronze) premium-bronze
    (if (is-eq tier tier-silver) premium-silver
    (if (is-eq tier tier-gold) premium-gold
    (if (is-eq tier tier-platinum) premium-platinum
        u0))))
)

;; Get coverage limit for tier
(define-read-only (get-tier-coverage (tier uint))
    (if (is-eq tier tier-bronze) coverage-bronze
    (if (is-eq tier tier-silver) coverage-silver
    (if (is-eq tier tier-gold) coverage-gold
    (if (is-eq tier tier-platinum) coverage-platinum
        u0))))
)

;; Join insurance pool
(define-public (join-pool (coverage-tier uint) (initial-premium uint))
    (begin
        (asserts! (not (var-get emergency-pause)) err-owner-only)
        (asserts! (is-none (map-get? members tx-sender)) err-already-member)
        (asserts! (and (>= coverage-tier tier-bronze) (<= coverage-tier tier-platinum)) err-invalid-coverage-tier)
        
        (let (
            (required-premium (get-tier-premium coverage-tier))
        )
            (asserts! (>= initial-premium required-premium) err-insufficient-funds)
            
            ;; Transfer premium to contract
            (try! (stx-transfer? initial-premium tx-sender (as-contract tx-sender)))
            
            ;; Register member
            (map-set members tx-sender {
                coverage-tier: coverage-tier,
                premium-paid-until: (+ stacks-block-height blocks-per-month),
                total-premiums-paid: initial-premium,
                claims-submitted: u0,
                claims-approved: u0,
                reputation-score: u100,
                join-date: stacks-block-height,
                last-premium-payment: stacks-block-height,
                annual-coverage-used: u0,
                member-status: "active"
            })
            
            ;; Update pool statistics
            (var-set total-pool-balance (+ (var-get total-pool-balance) initial-premium))
            (var-set total-members (+ (var-get total-members) u1))
            (map-set pool-stats "total-premiums" 
                (+ (default-to u0 (map-get? pool-stats "total-premiums")) initial-premium))
            
            (ok true)
        )
    )
)

;; Pay monthly premium
(define-public (pay-premium (amount uint))
    (let (
        (member-data (unwrap! (map-get? members tx-sender) err-not-member))
        (required-premium (get-tier-premium (get coverage-tier member-data)))
    )
        (asserts! (>= amount required-premium) err-insufficient-funds)
        (asserts! (not (var-get emergency-pause)) err-owner-only)
        
        ;; Transfer premium to contract
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        ;; Update member data
        (map-set members tx-sender
            (merge member-data {
                premium-paid-until: (+ (get premium-paid-until member-data) blocks-per-month),
                total-premiums-paid: (+ (get total-premiums-paid member-data) amount),
                last-premium-payment: stacks-block-height
            })
        )
        
        ;; Update pool balance
        (var-set total-pool-balance (+ (var-get total-pool-balance) amount))
        (map-set pool-stats "total-premiums" 
            (+ (default-to u0 (map-get? pool-stats "total-premiums")) amount))
        
        (ok true)
    )
)

;; Submit insurance claim
(define-public (submit-claim (claim-type (string-ascii 50)) 
                           (amount-requested uint) 
                           (description (string-ascii 500)) 
                           (evidence-hash (string-ascii 64)))
    (let (
        (claim-id (var-get next-claim-id))
        (member-data (unwrap! (map-get? members tx-sender) err-not-member))
        (max-coverage (get-tier-coverage (get coverage-tier member-data)))
    )
        (asserts! (is-active-member tx-sender) err-premium-overdue)
        (asserts! (> amount-requested u0) err-invalid-amount)
        (asserts! (<= amount-requested max-coverage) err-coverage-exceeded)
        (asserts! (<= (+ (get annual-coverage-used member-data) amount-requested) max-coverage) err-coverage-exceeded)
        
        ;; Create claim
        (map-set claims claim-id {
            claimant: tx-sender,
            claim-type: claim-type,
            amount-requested: amount-requested,
            description: description,
            evidence-hash: evidence-hash,
            submission-date: stacks-block-height,
            voting-deadline: (+ stacks-block-height voting-period),
            votes-for: u0,
            votes-against: u0,
            total-voters: u0,
            status: "pending",
            resolution-date: none,
            payout-amount: u0
        })
        
        ;; Update member claims count
        (map-set members tx-sender
            (merge member-data {
                claims-submitted: (+ (get claims-submitted member-data) u1)
            })
        )
        
        ;; Update claim counter
        (var-set next-claim-id (+ claim-id u1))
        (map-set pool-stats "total-claims" 
            (+ (default-to u0 (map-get? pool-stats "total-claims")) u1))
        
        (ok claim-id)
    )
)

;; Vote on insurance claim
(define-public (vote-on-claim (claim-id uint) (approve bool))
    (let (
        (claim-data (unwrap! (map-get? claims claim-id) err-claim-not-found))
        (member-data (unwrap! (map-get? members tx-sender) err-not-member))
        (voting-power (calculate-voting-power tx-sender))
    )
        (asserts! (is-active-member tx-sender) err-not-member)
        (asserts! (<= stacks-block-height (get voting-deadline claim-data)) err-claim-expired)
        (asserts! (is-eq (get status claim-data) "pending") err-claim-expired)
        (asserts! (is-none (map-get? claim-votes { claim-id: claim-id, voter: tx-sender })) err-already-voted)
        (asserts! (not (is-eq tx-sender (get claimant claim-data))) err-already-voted)
        
        ;; Record vote
        (map-set claim-votes { claim-id: claim-id, voter: tx-sender } {
            vote: approve,
            voting-power: voting-power,
            vote-timestamp: stacks-block-height
        })
        
        ;; Update claim vote counts
        (map-set claims claim-id
            (merge claim-data {
                votes-for: (if approve 
                    (+ (get votes-for claim-data) voting-power) 
                    (get votes-for claim-data)),
                votes-against: (if approve 
                    (get votes-against claim-data) 
                    (+ (get votes-against claim-data) voting-power)),
                total-voters: (+ (get total-voters claim-data) u1)
            })
        )
        
        (ok true)
    )
)

;; Calculate voting power based on reputation and stake
(define-read-only (calculate-voting-power (member principal))
    (match (map-get? members member)
        member-data
            (let (
                (reputation (get reputation-score member-data))
                (tier-multiplier (get coverage-tier member-data))
            )
                (+ reputation tier-multiplier)
            )
        u1
    )
)

;; Process claim after voting period
(define-public (process-claim (claim-id uint))
    (let (
        (claim-data (unwrap! (map-get? claims claim-id) err-claim-not-found))
        (total-votes (+ (get votes-for claim-data) (get votes-against claim-data)))
        (approval-rate (if (> total-votes u0) 
            (/ (* (get votes-for claim-data) u100) total-votes) 
            u0))
    )
        (asserts! (> stacks-block-height (get voting-deadline claim-data)) err-claim-expired)
        (asserts! (is-eq (get status claim-data) "pending") err-claim-expired)
        (asserts! (>= (get total-voters claim-data) min-votes-required) err-insufficient-funds)
        
        (if (>= approval-rate approval-threshold)
            ;; Approve and pay claim
            (begin
                (try! (pay-approved-claim claim-id))
                (map-set claims claim-id
                    (merge claim-data {
                        status: "approved",
                        resolution-date: (some stacks-block-height),
                        payout-amount: (get amount-requested claim-data)
                    })
                )
            )
            ;; Reject claim
            (map-set claims claim-id
                (merge claim-data {
                    status: "rejected",
                    resolution-date: (some stacks-block-height),
                    payout-amount: u0
                })
            )
        )
        
        (ok approval-rate)
    )
)

;; Internal function to pay approved claim
(define-private (pay-approved-claim (claim-id uint))
    (let (
        (claim-data (unwrap-panic (map-get? claims claim-id)))
        (claimant (get claimant claim-data))
        (payout-amount (get amount-requested claim-data))
        (member-data (unwrap-panic (map-get? members claimant)))
    )
        (asserts! (<= payout-amount (var-get total-pool-balance)) err-insufficient-funds)
        
        ;; Transfer payout to claimant
        (try! (as-contract (stx-transfer? payout-amount tx-sender claimant)))
        
        ;; Update pool balance
        (var-set total-pool-balance (- (var-get total-pool-balance) payout-amount))
        
        ;; Update member data
        (map-set members claimant
            (merge member-data {
                claims-approved: (+ (get claims-approved member-data) u1),
                annual-coverage-used: (+ (get annual-coverage-used member-data) payout-amount),
                reputation-score: (+ (get reputation-score member-data) u5)
            })
        )
        
        ;; Update statistics
        (map-set pool-stats "total-payouts" 
            (+ (default-to u0 (map-get? pool-stats "total-payouts")) payout-amount))
        
        (ok true)
    )
)

;; Admin functions
(define-public (set-emergency-pause (paused bool))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set emergency-pause paused)
        (ok true)
    )
)

(define-public (set-contract-owner (new-owner principal))
    (begin
        (asserts! (is-contract-owner) err-owner-only)
        (var-set contract-owner new-owner)
        (ok true)
    )
)

;; Read-only functions
(define-read-only (get-member-info (member principal))
    (map-get? members member)
)

(define-read-only (get-claim-info (claim-id uint))
    (map-get? claims claim-id)
)

(define-read-only (get-claim-vote (claim-id uint) (voter principal))
    (map-get? claim-votes { claim-id: claim-id, voter: voter })
)

(define-read-only (get-pool-stats)
    {
        total-pool-balance: (var-get total-pool-balance),
        total-members: (var-get total-members),
        total-claims: (default-to u0 (map-get? pool-stats "total-claims")),
        total-premiums: (default-to u0 (map-get? pool-stats "total-premiums")),
        total-payouts: (default-to u0 (map-get? pool-stats "total-payouts")),
        emergency-pause: (var-get emergency-pause)
    }
)

(define-read-only (get-member-coverage-remaining (member principal))
    (match (map-get? members member)
        member-data
            (let (
                (max-coverage (get-tier-coverage (get coverage-tier member-data)))
                (used-coverage (get annual-coverage-used member-data))
            )
                (some (- max-coverage used-coverage))
            )
        none
    )
)

(define-read-only (get-contract-owner)
    (var-get contract-owner)
)
