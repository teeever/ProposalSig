;; ProposalSig
;; Rates governance-proposal authors on drafting quality, community reception,
;; and execution success rates. Scores are tracked per author and updated as
;; proposals move through their lifecycle.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-NOT-FOUND             (err u101))
(define-constant ERR-ALREADY-EXISTS        (err u102))
(define-constant ERR-UNAUTHORIZED          (err u103))
(define-constant ERR-INVALID-SCORE        (err u104))
(define-constant ERR-INVALID-STATE        (err u105))
(define-constant ERR-ALREADY-RATED        (err u106))
(define-constant ERR-PROPOSAL-CLOSED      (err u107))
(define-constant ERR-NOT-REVIEWER         (err u108))
(define-constant ERR-SELF-RATE            (err u109))

;; Proposal states
(define-constant STATE-DRAFT      u0)
(define-constant STATE-ACTIVE     u1)
(define-constant STATE-PASSED     u2)
(define-constant STATE-REJECTED   u3)
(define-constant STATE-EXECUTED   u4)
(define-constant STATE-FAILED     u5)

;; Score bounds (1-10)
(define-constant MIN-SCORE u1)
(define-constant MAX-SCORE u10)

;; ---------------------------------------------------------------------------
;; Data vars
;; ---------------------------------------------------------------------------

(define-data-var proposal-nonce uint u0)
(define-data-var reviewer-count  uint u0)

;; ---------------------------------------------------------------------------
;; Data maps
;; ---------------------------------------------------------------------------

;; Core proposal record
(define-map proposals
  { proposal-id: uint }
  {
    author:           principal,
    title:            (string-ascii 128),
    description-hash: (buff 32),         ;; sha256 of off-chain description
    state:            uint,
    created-at:       uint,              ;; stacks-block-height at submission
    closed-at:        uint,              ;; block when state became terminal
    votes-for:        uint,
    votes-against:    uint,
    execution-block:  uint               ;; block when execution was attempted (0 = not yet)
  }
)

;; Per-author aggregate reputation
(define-map author-reputation
  { author: principal }
  {
    proposals-submitted:   uint,
    proposals-passed:      uint,
    proposals-executed:    uint,
    proposals-failed:      uint,
    ;; Sum accumulators (divided by count to get average off-chain or via read-only)
    total-drafting-score:  uint,
    drafting-ratings:      uint,
    total-reception-score: uint,
    reception-ratings:     uint,
    total-execution-score: uint,
    execution-ratings:     uint
  }
)

;; Individual drafting ratings (submitted by approved reviewers before voting closes)
(define-map drafting-ratings
  { proposal-id: uint, reviewer: principal }
  { score: uint, comment-hash: (buff 32), rated-at: uint }
)

;; Individual community-reception ratings (submitted after voting closes)
(define-map reception-ratings
  { proposal-id: uint, reviewer: principal }
  { score: uint, comment-hash: (buff 32), rated-at: uint }
)

;; Individual execution-success ratings (submitted after execution attempt)
(define-map execution-ratings
  { proposal-id: uint, reviewer: principal }
  { score: uint, comment-hash: (buff 32), rated-at: uint }
)

;; Approved reviewers registry
(define-map reviewers
  { reviewer: principal }
  { active: bool, added-at: uint }
)

;; Vote tracking (one vote per principal per proposal)
(define-map votes
  { proposal-id: uint, voter: principal }
  { support: bool, cast-at: uint }
)

;; ---------------------------------------------------------------------------
;; Private helpers
;; ---------------------------------------------------------------------------

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-reviewer (addr principal))
  (match (map-get? reviewers { reviewer: addr })
    entry (get active entry)
    false
  )
)

(define-private (valid-score (s uint))
  (and (>= s MIN-SCORE) (<= s MAX-SCORE))
)

;; Initialize author-reputation record if it does not exist
(define-private (ensure-author-record (author principal))
  (if (is-none (map-get? author-reputation { author: author }))
    (map-set author-reputation
      { author: author }
      {
        proposals-submitted:   u0,
        proposals-passed:      u0,
        proposals-executed:    u0,
        proposals-failed:      u0,
        total-drafting-score:  u0,
        drafting-ratings:      u0,
        total-reception-score: u0,
        reception-ratings:     u0,
        total-execution-score: u0,
        execution-ratings:     u0
      }
    )
    true
  )
)

;; ---------------------------------------------------------------------------
;; Reviewer management (owner only)
;; ---------------------------------------------------------------------------

(define-public (add-reviewer (reviewer principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-none (map-get? reviewers { reviewer: reviewer })) ERR-ALREADY-EXISTS)
    (map-set reviewers
      { reviewer: reviewer }
      { active: true, added-at: stacks-block-height }
    )
    (var-set reviewer-count (+ (var-get reviewer-count) u1))
    (ok true)
  )
)

(define-public (remove-reviewer (reviewer principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-some (map-get? reviewers { reviewer: reviewer })) ERR-NOT-FOUND)
    (map-set reviewers
      { reviewer: reviewer }
      { active: false, added-at: stacks-block-height }
    )
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Proposal lifecycle
;; ---------------------------------------------------------------------------

;; Submit a new proposal (anyone can author a proposal)
(define-public (submit-proposal
    (title            (string-ascii 128))
    (description-hash (buff 32)))
  (let (
    (id (+ (var-get proposal-nonce) u1))
  )
    (ensure-author-record tx-sender)
    (map-set proposals
      { proposal-id: id }
      {
        author:           tx-sender,
        title:            title,
        description-hash: description-hash,
        state:            STATE-DRAFT,
        created-at:       stacks-block-height,
        closed-at:        u0,
        votes-for:        u0,
        votes-against:    u0,
        execution-block:  u0
      }
    )
    (var-set proposal-nonce id)
    ;; Increment author submission counter
    (match (map-get? author-reputation { author: tx-sender })
      rep (map-set author-reputation
            { author: tx-sender }
            (merge rep { proposals-submitted: (+ (get proposals-submitted rep) u1) })
          )
      false
    )
    (ok id)
  )
)

;; Owner or reviewer advances a proposal from DRAFT -> ACTIVE
(define-public (activate-proposal (proposal-id uint))
  (let (
    (p (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-NOT-FOUND))
  )
    (asserts! (or (is-owner) (is-reviewer tx-sender)) ERR-UNAUTHORIZED)
    (asserts! (is-eq (get state p) STATE-DRAFT) ERR-INVALID-STATE)
    (map-set proposals
      { proposal-id: proposal-id }
      (merge p { state: STATE-ACTIVE })
    )
    (ok true)
  )
)

;; Cast a vote on an ACTIVE proposal (one vote per address)
(define-public (cast-vote (proposal-id uint) (support bool))
  (let (
    (p (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-NOT-FOUND))
  )
    (asserts! (is-eq (get state p) STATE-ACTIVE) ERR-INVALID-STATE)
    (asserts! (is-none (map-get? votes { proposal-id: proposal-id, voter: tx-sender })) ERR-ALREADY-RATED)
    (map-set votes
      { proposal-id: proposal-id, voter: tx-sender }
      { support: support, cast-at: stacks-block-height }
    )
    (map-set proposals
      { proposal-id: proposal-id }
      (merge p {
        votes-for:     (if support (+ (get votes-for p) u1) (get votes-for p)),
        votes-against: (if support (get votes-against p) (+ (get votes-against p) u1))
      })
    )
    (ok true)
  )
)

;; Owner closes voting and sets outcome (PASSED or REJECTED)
(define-public (close-voting (proposal-id uint) (passed bool))
  (let (
    (p         (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-NOT-FOUND))
    (new-state (if passed STATE-PASSED STATE-REJECTED))
    (author    (get author p))
  )
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-eq (get state p) STATE-ACTIVE) ERR-INVALID-STATE)
    (map-set proposals
      { proposal-id: proposal-id }
      (merge p { state: new-state, closed-at: stacks-block-height })
    )
    ;; Update author passed counter
    (match (map-get? author-reputation { author: author })
      rep (map-set author-reputation
            { author: author }
            (merge rep {
              proposals-passed: (if passed
                                  (+ (get proposals-passed rep) u1)
                                  (get proposals-passed rep))
            })
          )
      false
    )
    (ok true)
  )
)

;; Owner records execution attempt on a PASSED proposal
(define-public (record-execution (proposal-id uint) (success bool))
  (let (
    (p         (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-NOT-FOUND))
    (new-state (if success STATE-EXECUTED STATE-FAILED))
    (author    (get author p))
  )
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (is-eq (get state p) STATE-PASSED) ERR-INVALID-STATE)
    (map-set proposals
      { proposal-id: proposal-id }
      (merge p {
        state:           new-state,
        closed-at:       stacks-block-height,
        execution-block: stacks-block-height
      })
    )
    ;; Update author execution/failure counters
    (match (map-get? author-reputation { author: author })
      rep (map-set author-reputation
            { author: author }
            (merge rep {
              proposals-executed: (if success
                                    (+ (get proposals-executed rep) u1)
                                    (get proposals-executed rep)),
              proposals-failed:   (if success
                                    (get proposals-failed rep)
                                    (+ (get proposals-failed rep) u1))
            })
          )
      false
    )
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Rating functions
;; ---------------------------------------------------------------------------

;; Rate drafting quality - available while proposal is DRAFT or ACTIVE
(define-public (rate-drafting
    (proposal-id  uint)
    (score        uint)
    (comment-hash (buff 32)))
  (let (
    (p      (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-NOT-FOUND))
    (author (get author p))
    (state  (get state p))
  )
    (asserts! (is-reviewer tx-sender) ERR-NOT-REVIEWER)
    (asserts! (not (is-eq tx-sender author)) ERR-SELF-RATE)
    (asserts! (valid-score score) ERR-INVALID-SCORE)
    (asserts! (or (is-eq state STATE-DRAFT) (is-eq state STATE-ACTIVE)) ERR-PROPOSAL-CLOSED)
    (asserts!
      (is-none (map-get? drafting-ratings { proposal-id: proposal-id, reviewer: tx-sender }))
      ERR-ALREADY-RATED
    )
    (map-set drafting-ratings
      { proposal-id: proposal-id, reviewer: tx-sender }
      { score: score, comment-hash: comment-hash, rated-at: stacks-block-height }
    )
    ;; Accumulate into author reputation
    (match (map-get? author-reputation { author: author })
      rep (map-set author-reputation
            { author: author }
            (merge rep {
              total-drafting-score: (+ (get total-drafting-score rep) score),
              drafting-ratings:     (+ (get drafting-ratings rep) u1)
            })
          )
      false
    )
    (ok true)
  )
)

;; Rate community reception - available once voting is closed (PASSED or REJECTED)
(define-public (rate-reception
    (proposal-id  uint)
    (score        uint)
    (comment-hash (buff 32)))
  (let (
    (p      (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-NOT-FOUND))
    (author (get author p))
    (state  (get state p))
  )
    (asserts! (is-reviewer tx-sender) ERR-NOT-REVIEWER)
    (asserts! (not (is-eq tx-sender author)) ERR-SELF-RATE)
    (asserts! (valid-score score) ERR-INVALID-SCORE)
    (asserts! (or (is-eq state STATE-PASSED) (is-eq state STATE-REJECTED)) ERR-INVALID-STATE)
    (asserts!
      (is-none (map-get? reception-ratings { proposal-id: proposal-id, reviewer: tx-sender }))
      ERR-ALREADY-RATED
    )
    (map-set reception-ratings
      { proposal-id: proposal-id, reviewer: tx-sender }
      { score: score, comment-hash: comment-hash, rated-at: stacks-block-height }
    )
    (match (map-get? author-reputation { author: author })
      rep (map-set author-reputation
            { author: author }
            (merge rep {
              total-reception-score: (+ (get total-reception-score rep) score),
              reception-ratings:     (+ (get reception-ratings rep) u1)
            })
          )
      false
    )
    (ok true)
  )
)

;; Rate execution success - available once execution is recorded (EXECUTED or FAILED)
(define-public (rate-execution
    (proposal-id  uint)
    (score        uint)
    (comment-hash (buff 32)))
  (let (
    (p      (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR-NOT-FOUND))
    (author (get author p))
    (state  (get state p))
  )
    (asserts! (is-reviewer tx-sender) ERR-NOT-REVIEWER)
    (asserts! (not (is-eq tx-sender author)) ERR-SELF-RATE)
    (asserts! (valid-score score) ERR-INVALID-SCORE)
    (asserts! (or (is-eq state STATE-EXECUTED) (is-eq state STATE-FAILED)) ERR-INVALID-STATE)
    (asserts!
      (is-none (map-get? execution-ratings { proposal-id: proposal-id, reviewer: tx-sender }))
      ERR-ALREADY-RATED
    )
    (map-set execution-ratings
      { proposal-id: proposal-id, reviewer: tx-sender }
      { score: score, comment-hash: comment-hash, rated-at: stacks-block-height }
    )
    (match (map-get? author-reputation { author: author })
      rep (map-set author-reputation
            { author: author }
            (merge rep {
              total-execution-score: (+ (get total-execution-score rep) score),
              execution-ratings:     (+ (get execution-ratings rep) u1)
            })
          )
      false
    )
    (ok true)
  )
)

;; ---------------------------------------------------------------------------
;; Read-only functions
;; ---------------------------------------------------------------------------

(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

(define-read-only (get-author-reputation (author principal))
  (map-get? author-reputation { author: author })
)

;; Returns average drafting score scaled by 100 for two decimal places of precision.
;; e.g. a true average of 7.5 is returned as u750. Returns u0 if no ratings yet.
(define-read-only (get-avg-drafting-score (author principal))
  (match (map-get? author-reputation { author: author })
    rep (if (> (get drafting-ratings rep) u0)
          (/ (* (get total-drafting-score rep) u100) (get drafting-ratings rep))
          u0)
    u0
  )
)

;; Returns average reception score scaled by 100
(define-read-only (get-avg-reception-score (author principal))
  (match (map-get? author-reputation { author: author })
    rep (if (> (get reception-ratings rep) u0)
          (/ (* (get total-reception-score rep) u100) (get reception-ratings rep))
          u0)
    u0
  )
)

;; Returns average execution score scaled by 100
(define-read-only (get-avg-execution-score (author principal))
  (match (map-get? author-reputation { author: author })
    rep (if (> (get execution-ratings rep) u0)
          (/ (* (get total-execution-score rep) u100) (get execution-ratings rep))
          u0)
    u0
  )
)

;; Returns execution success rate as an integer percentage (0-100).
;; e.g. 3 executed out of 4 attempts returns u75.
(define-read-only (get-execution-success-rate (author principal))
  (match (map-get? author-reputation { author: author })
    rep (let (
          (attempts (+ (get proposals-executed rep) (get proposals-failed rep)))
        )
          (if (> attempts u0)
            (/ (* (get proposals-executed rep) u100) attempts)
            u0)
        )
    u0
  )
)

;; Returns composite reputation score (weighted average scaled by 100):
;;   drafting 30% + reception 40% + execution 30%
;; All per-dimension averages are first scaled by 100, so the result is also scaled by 100.
(define-read-only (get-composite-score (author principal))
  (match (map-get? author-reputation { author: author })
    rep (let (
          (d-count (get drafting-ratings rep))
          (r-count (get reception-ratings rep))
          (e-count (get execution-ratings rep))
          (d-avg   (if (> d-count u0)
                     (/ (* (get total-drafting-score rep) u100) d-count)
                     u0))
          (r-avg   (if (> r-count u0)
                     (/ (* (get total-reception-score rep) u100) r-count)
                     u0))
          (e-avg   (if (> e-count u0)
                     (/ (* (get total-execution-score rep) u100) e-count)
                     u0))
        )
          ;; Weighted sum: 30% drafting + 40% reception + 30% execution, divided by 100
          (/ (+ (* d-avg u30) (+ (* r-avg u40) (* e-avg u30))) u100)
        )
    u0
  )
)

(define-read-only (get-drafting-rating (proposal-id uint) (reviewer principal))
  (map-get? drafting-ratings { proposal-id: proposal-id, reviewer: reviewer })
)

(define-read-only (get-reception-rating (proposal-id uint) (reviewer principal))
  (map-get? reception-ratings { proposal-id: proposal-id, reviewer: reviewer })
)

(define-read-only (get-execution-rating (proposal-id uint) (reviewer principal))
  (map-get? execution-ratings { proposal-id: proposal-id, reviewer: reviewer })
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (is-active-reviewer (addr principal))
  (is-reviewer addr)
)

(define-read-only (get-total-proposals)
  (var-get proposal-nonce)
)

(define-read-only (get-reviewer-count)
  (var-get reviewer-count)
)

(define-read-only (get-contract-owner)
  CONTRACT-OWNER
)
