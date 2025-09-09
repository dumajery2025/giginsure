;; Giginsure DAO Governance Contract
;; Decentralized governance for insurance pool management and decision-making

;; Error constants
(define-constant err-owner-only (err u200))
(define-constant err-not-member (err u201))
(define-constant err-already-voted (err u202))
(define-constant err-proposal-not-found (err u203))
(define-constant err-proposal-expired (err u204))
(define-constant err-proposal-not-active (err u205))
(define-constant err-insufficient-stake (err u206))
(define-constant err-invalid-proposal-type (err u207))
(define-constant err-quorum-not-met (err u208))
(define-constant err-execution-failed (err u209))

;; Proposal type constants
(define-constant proposal-type-parameter u1)
(define-constant proposal-type-emergency u2)
(define-constant proposal-type-treasury u3)
(define-constant proposal-type-member-action u4)
(define-constant proposal-type-system-upgrade u5)

;; Voting constants
(define-constant voting-period-standard u2016)      ;; 14 days
(define-constant voting-period-emergency u432)      ;; 3 days
(define-constant min-stake-to-propose u10000000)    ;; 10 STX to create proposal
(define-constant quorum-threshold u33)              ;; 33% of total stake must vote
(define-constant supermajority-threshold u66)       ;; 66% approval for critical changes

;; Data variables
(define-data-var dao-treasury uint u0)
(define-data-var total-staked-tokens uint u0)
(define-data-var next-proposal-id uint u1)
(define-data-var governance-token-supply uint u1000000000000) ;; 1M GIGI tokens
(define-data-var dao-contract-owner principal tx-sender)

;; Member staking and governance data
(define-map dao-members principal {
    staked-tokens: uint,
    voting-power: uint,
    reputation-score: uint,
    proposals-created: uint,
    votes-cast: uint,
    delegate: (optional principal),
    join-timestamp: uint,
    last-activity: uint
})

;; Governance proposals
(define-map proposals uint {
    proposer: principal,
    proposal-type: uint,
    title: (string-ascii 100),
    description: (string-ascii 1000),
    target-contract: (optional principal),
    function-name: (optional (string-ascii 50)),
    parameters: (optional (string-ascii 500)),
    voting-start: uint,
    voting-end: uint,
    votes-for: uint,
    votes-against: uint,
    abstain-votes: uint,
    total-voting-power: uint,
    status: (string-ascii 20),
    execution-timestamp: (optional uint),
    required-majority: uint
})

;; Individual votes on proposals
(define-map proposal-votes { proposal-id: uint, voter: principal } {
    vote: (string-ascii 10),
    voting-power: uint,
    timestamp: uint,
    delegated-power: uint
})

;; Vote delegation
(define-map delegations { delegator: principal, delegate: principal } {
    delegation-start: uint,
    voting-power-delegated: uint,
    active: bool
})

;; Treasury operations
(define-map treasury-operations uint {
    operation-type: (string-ascii 30),
    amount: uint,
    recipient: (optional principal),
    purpose: (string-ascii 200),
    timestamp: uint,
    executed-by: principal
})

;; System parameters that can be governed
(define-map governance-parameters (string-ascii 30) uint)

;; Initialize governance parameters
(map-set governance-parameters "min-stake-proposal" min-stake-to-propose)
(map-set governance-parameters "voting-period" voting-period-standard)
(map-set governance-parameters "quorum-threshold" quorum-threshold)
(map-set governance-parameters "supermajority" supermajority-threshold)

;; Check if address is a DAO member with sufficient stake
(define-read-only (is-dao-member (member principal))
    (match (map-get? dao-members member)
        member-data (> (get staked-tokens member-data) u0)
        false
    )
)

;; Calculate total voting power including delegations
(define-read-only (get-total-voting-power (member principal))
    (match (map-get? dao-members member)
        member-data
            (let (
                (base-power (get voting-power member-data))
                (delegated-power (get-delegated-voting-power member))
            )
                (+ base-power delegated-power)
            )
        u0
    )
)

;; Get voting power delegated to a member
(define-read-only (get-delegated-voting-power (delegate principal))
    ;; This would typically iterate through delegations, simplified for this example
    u0
)

;; Join DAO by staking tokens
(define-public (join-dao (stake-amount uint))
    (begin
        (asserts! (> stake-amount u0) err-insufficient-stake)
        (asserts! (is-none (map-get? dao-members tx-sender)) err-already-voted)
        
        ;; Transfer stake to contract (in real implementation, this would be governance tokens)
        (try! (stx-transfer? stake-amount tx-sender (as-contract tx-sender)))
        
        ;; Register DAO member
        (map-set dao-members tx-sender {
            staked-tokens: stake-amount,
            voting-power: stake-amount,
            reputation-score: u100,
            proposals-created: u0,
            votes-cast: u0,
            delegate: none,
            join-timestamp: stacks-block-height,
            last-activity: stacks-block-height
        })
        
        ;; Update total staked tokens
        (var-set total-staked-tokens (+ (var-get total-staked-tokens) stake-amount))
        (var-set dao-treasury (+ (var-get dao-treasury) stake-amount))
        
        (ok true)
    )
)

;; Stake additional tokens
(define-public (increase-stake (additional-amount uint))
    (let (
        (member-data (unwrap! (map-get? dao-members tx-sender) err-not-member))
    )
        (asserts! (> additional-amount u0) err-insufficient-stake)
        
        ;; Transfer additional stake
        (try! (stx-transfer? additional-amount tx-sender (as-contract tx-sender)))
        
        ;; Update member data
        (map-set dao-members tx-sender
            (merge member-data {
                staked-tokens: (+ (get staked-tokens member-data) additional-amount),
                voting-power: (+ (get voting-power member-data) additional-amount),
                last-activity: stacks-block-height
            })
        )
        
        ;; Update totals
        (var-set total-staked-tokens (+ (var-get total-staked-tokens) additional-amount))
        (var-set dao-treasury (+ (var-get dao-treasury) additional-amount))
        
        (ok true)
    )
)

;; Create governance proposal
(define-public (create-proposal (proposal-type uint)
                               (title (string-ascii 100))
                               (description (string-ascii 1000))
                               (target-contract (optional principal))
                               (function-name (optional (string-ascii 50)))
                               (parameters (optional (string-ascii 500))))
    (let (
        (proposal-id (var-get next-proposal-id))
        (member-data (unwrap! (map-get? dao-members tx-sender) err-not-member))
        (min-stake (default-to min-stake-to-propose (map-get? governance-parameters "min-stake-proposal")))
        (voting-duration (if (is-eq proposal-type proposal-type-emergency)
            voting-period-emergency
            voting-period-standard))
        (required-majority (if (>= proposal-type proposal-type-treasury)
            supermajority-threshold
            u51))
    )
        (asserts! (>= (get staked-tokens member-data) min-stake) err-insufficient-stake)
        (asserts! (and (>= proposal-type proposal-type-parameter) 
                      (<= proposal-type proposal-type-system-upgrade)) err-invalid-proposal-type)
        
        ;; Create proposal
        (map-set proposals proposal-id {
            proposer: tx-sender,
            proposal-type: proposal-type,
            title: title,
            description: description,
            target-contract: target-contract,
            function-name: function-name,
            parameters: parameters,
            voting-start: stacks-block-height,
            voting-end: (+ stacks-block-height voting-duration),
            votes-for: u0,
            votes-against: u0,
            abstain-votes: u0,
            total-voting-power: u0,
            status: "active",
            execution-timestamp: none,
            required-majority: required-majority
        })
        
        ;; Update member stats
        (map-set dao-members tx-sender
            (merge member-data {
                proposals-created: (+ (get proposals-created member-data) u1),
                last-activity: stacks-block-height
            })
        )
        
        ;; Increment proposal counter
        (var-set next-proposal-id (+ proposal-id u1))
        
        (ok proposal-id)
    )
)

;; Vote on proposal
(define-public (vote-on-proposal (proposal-id uint) (vote (string-ascii 10)))
    (let (
        (proposal-data (unwrap! (map-get? proposals proposal-id) err-proposal-not-found))
        (member-data (unwrap! (map-get? dao-members tx-sender) err-not-member))
        (voting-power (get-total-voting-power tx-sender))
    )
        (asserts! (is-dao-member tx-sender) err-not-member)
        (asserts! (<= stacks-block-height (get voting-end proposal-data)) err-proposal-expired)
        (asserts! (is-eq (get status proposal-data) "active") err-proposal-not-active)
        (asserts! (is-none (map-get? proposal-votes { proposal-id: proposal-id, voter: tx-sender })) err-already-voted)
        (asserts! (or (is-eq vote "for") (is-eq vote "against") (is-eq vote "abstain")) err-invalid-proposal-type)
        
        ;; Record vote
        (map-set proposal-votes { proposal-id: proposal-id, voter: tx-sender } {
            vote: vote,
            voting-power: voting-power,
            timestamp: stacks-block-height,
            delegated-power: (get-delegated-voting-power tx-sender)
        })
        
        ;; Update proposal vote counts
        (map-set proposals proposal-id
            (merge proposal-data {
                votes-for: (if (is-eq vote "for") 
                    (+ (get votes-for proposal-data) voting-power)
                    (get votes-for proposal-data)),
                votes-against: (if (is-eq vote "against") 
                    (+ (get votes-against proposal-data) voting-power)
                    (get votes-against proposal-data)),
                abstain-votes: (if (is-eq vote "abstain") 
                    (+ (get abstain-votes proposal-data) voting-power)
                    (get abstain-votes proposal-data)),
                total-voting-power: (+ (get total-voting-power proposal-data) voting-power)
            })
        )
        
        ;; Update member voting stats
        (map-set dao-members tx-sender
            (merge member-data {
                votes-cast: (+ (get votes-cast member-data) u1),
                last-activity: stacks-block-height,
                reputation-score: (+ (get reputation-score member-data) u1)
            })
        )
        
        (ok true)
    )
)

;; Execute proposal after voting period
(define-public (execute-proposal (proposal-id uint))
    (let (
        (proposal-data (unwrap! (map-get? proposals proposal-id) err-proposal-not-found))
        (total-votes (+ (+ (get votes-for proposal-data) (get votes-against proposal-data)) (get abstain-votes proposal-data)))
        (quorum-met (>= (/ (* total-votes u100) (var-get total-staked-tokens)) quorum-threshold))
        (approval-rate (if (> (+ (get votes-for proposal-data) (get votes-against proposal-data)) u0)
            (/ (* (get votes-for proposal-data) u100) 
               (+ (get votes-for proposal-data) (get votes-against proposal-data)))
            u0))
    )
        (asserts! (> stacks-block-height (get voting-end proposal-data)) err-proposal-expired)
        (asserts! (is-eq (get status proposal-data) "active") err-proposal-not-active)
        (asserts! quorum-met err-quorum-not-met)
        
        (if (>= approval-rate (get required-majority proposal-data))
            ;; Proposal approved - execute
            (begin
                (map-set proposals proposal-id
                    (merge proposal-data {
                        status: "executed",
                        execution-timestamp: (some stacks-block-height)
                    })
                )
                (execute-proposal-action proposal-id)
            )
            ;; Proposal rejected
            (begin
                (map-set proposals proposal-id
                    (merge proposal-data {
                        status: "rejected",
                        execution-timestamp: (some stacks-block-height)
                    })
                )
                (ok false)
            )
        )
    )
)

;; Execute the actual proposal action
(define-private (execute-proposal-action (proposal-id uint))
    (let (
        (proposal-data (unwrap-panic (map-get? proposals proposal-id)))
    )
        ;; Different execution logic based on proposal type
        (if (is-eq (get proposal-type proposal-data) proposal-type-parameter)
            (execute-parameter-change proposal-id)
        (if (is-eq (get proposal-type proposal-data) proposal-type-treasury)
            (execute-treasury-operation proposal-id)
        (if (is-eq (get proposal-type proposal-data) proposal-type-emergency)
            (execute-emergency-action proposal-id)
            (ok true))))
    )
)

;; Execute parameter change
(define-private (execute-parameter-change (proposal-id uint))
    ;; Implementation would parse parameters and update governance settings
    (ok true)
)

;; Execute treasury operation
(define-private (execute-treasury-operation (proposal-id uint))
    ;; Implementation would handle treasury fund transfers
    (ok true)
)

;; Execute emergency action
(define-private (execute-emergency-action (proposal-id uint))
    ;; Implementation would handle emergency procedures
    (ok true)
)

;; Delegate voting power
(define-public (delegate-voting-power (delegate principal) (amount uint))
    (let (
        (member-data (unwrap! (map-get? dao-members tx-sender) err-not-member))
        (delegate-data (unwrap! (map-get? dao-members delegate) err-not-member))
    )
        (asserts! (<= amount (get voting-power member-data)) err-insufficient-stake)
        (asserts! (not (is-eq tx-sender delegate)) err-invalid-proposal-type)
        
        ;; Create delegation
        (map-set delegations { delegator: tx-sender, delegate: delegate } {
            delegation-start: stacks-block-height,
            voting-power-delegated: amount,
            active: true
        })
        
        ;; Update delegator voting power
        (map-set dao-members tx-sender
            (merge member-data {
                voting-power: (- (get voting-power member-data) amount),
                delegate: (some delegate),
                last-activity: stacks-block-height
            })
        )
        
        (ok true)
    )
)

;; Admin functions
(define-public (set-dao-owner (new-owner principal))
    (begin
        (asserts! (is-eq tx-sender (var-get dao-contract-owner)) err-owner-only)
        (var-set dao-contract-owner new-owner)
        (ok true)
    )
)

;; Read-only functions
(define-read-only (get-dao-member (member principal))
    (map-get? dao-members member)
)

(define-read-only (get-proposal (proposal-id uint))
    (map-get? proposals proposal-id)
)

(define-read-only (get-proposal-vote (proposal-id uint) (voter principal))
    (map-get? proposal-votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-dao-stats)
    {
        dao-treasury: (var-get dao-treasury),
        total-staked-tokens: (var-get total-staked-tokens),
        governance-token-supply: (var-get governance-token-supply),
        next-proposal-id: (var-get next-proposal-id)
    }
)

(define-read-only (get-governance-parameter (param-name (string-ascii 30)))
    (map-get? governance-parameters param-name)
)

(define-read-only (get-delegation (delegator principal) (delegate principal))
    (map-get? delegations { delegator: delegator, delegate: delegate })
)

(define-read-only (calculate-quorum-for-proposal (proposal-id uint))
    (let (
        (proposal-data (unwrap! (map-get? proposals proposal-id) (err u404)))
        (total-participation (get total-voting-power proposal-data))
        (total-eligible (var-get total-staked-tokens))
    )
        (ok (/ (* total-participation u100) total-eligible))
    )
)
