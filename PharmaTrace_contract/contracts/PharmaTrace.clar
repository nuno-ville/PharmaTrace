;; title: PharmaTrace
;; version: 1.0.0
;; summary: Issues a unique NFT per pharmaceutical batch, providing irrefutable
;;          on-chain anti-counterfeiting proof and full lifecycle traceability.
;; description:
;;   PharmaTrace mints one SIP-009-style NFT per pharmaceutical batch.
;;   Each token carries rich on-chain metadata (drug name, lot number, expiry,
;;   etc.) plus a complete, tamper-proof audit trail of every supply-chain event
;;   -- from manufacture through QA, distribution, pharmacy dispensing, and
;;   optionally recall / destruction.  Temperature-breach reporting, multi-role
;;   access control, and an authenticity-verification query complete the system.

;; ============================================================
;; TRAITS
;; ============================================================

(define-trait nft-trait
  (
    (get-last-token-id () (response uint uint))
    (get-token-uri (uint) (response (optional (string-ascii 256)) uint))
    (get-owner (uint) (response (optional principal) uint))
    (transfer (uint principal principal) (response bool uint))
  )
)

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED        (err u100))
(define-constant ERR-NOT-FOUND             (err u101))
(define-constant ERR-ALREADY-EXISTS        (err u102))
(define-constant ERR-INVALID-STATUS        (err u103))
(define-constant ERR-BATCH-RECALLED        (err u104))
(define-constant ERR-BATCH-EXPIRED         (err u105))
(define-constant ERR-INVALID-PARAM         (err u106))
(define-constant ERR-NOT-TOKEN-OWNER       (err u107))
(define-constant ERR-ROLE-EXISTS           (err u108))
(define-constant ERR-ROLE-NOT-FOUND        (err u109))
(define-constant ERR-TRANSFER-LOCKED       (err u110))
(define-constant ERR-ALREADY-VERIFIED      (err u111))

;; Batch status codes
(define-constant STATUS-MANUFACTURED  u1)
(define-constant STATUS-QA-APPROVED   u2)
(define-constant STATUS-IN-TRANSIT    u3)
(define-constant STATUS-AT-WAREHOUSE  u4)
(define-constant STATUS-AT-PHARMACY   u5)
(define-constant STATUS-DISPENSED     u6)
(define-constant STATUS-RECALLED      u7)
(define-constant STATUS-EXPIRED       u8)
(define-constant STATUS-DESTROYED     u9)

;; Role codes
(define-constant ROLE-MANUFACTURER u1)
(define-constant ROLE-QA-INSPECTOR u2)
(define-constant ROLE-DISTRIBUTOR  u3)
(define-constant ROLE-PHARMACY     u4)
(define-constant ROLE-REGULATOR    u5)
(define-constant ROLE-AUDITOR      u6)

;; ============================================================
;; TOKEN DEFINITIONS
;; ============================================================

(define-non-fungible-token pharma-batch uint)

;; ============================================================
;; DATA VARS
;; ============================================================

;; Auto-incrementing token ID
(define-data-var last-token-id uint u0)

;; Total supply tracker
(define-data-var total-supply uint u0)

;; Contract pause flag (emergency stop)
(define-data-var contract-paused bool false)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Authorized roles: principal -> role-id -> active record
(define-map authorized-roles
  { account: principal, role: uint }
  { active: bool, granted-by: principal, granted-at: uint }
)

;; Core batch metadata stored on-chain
(define-map batch-metadata
  uint  ;; token-id
  {
    batch-id:          (string-ascii 64),   ;; e.g. "BATCH-2026-00123"
    drug-name:         (string-ascii 128),  ;; e.g. "Amoxicillin 500mg"
    drug-code:         (string-ascii 32),   ;; NDC / EAN code
    manufacturer:      principal,
    manufacture-date:  uint,                ;; block height at manufacture
    expiry-date:       uint,                ;; block height representing expiry
    quantity:          uint,                ;; units in batch
    dosage-form:       (string-ascii 64),   ;; e.g. "Capsule"
    strength:          (string-ascii 32),   ;; e.g. "500mg"
    storage-condition: (string-ascii 64),   ;; e.g. "Store below 25C"
    country-of-origin: (string-ascii 32),
    lot-number:        (string-ascii 32),
    serial-number:     (string-ascii 64),
    metadata-uri:      (string-ascii 256),  ;; IPFS / HTTPS URI for full docs
    status:            uint,
    transfer-locked:   bool
  }
)

;; QA / Regulatory verifications
(define-map batch-verifications
  uint  ;; token-id
  {
    qa-approved:       bool,
    qa-inspector:      (optional principal),
    qa-timestamp:      uint,
    regulatory-passed: bool,
    regulator:         (optional principal),
    regulatory-ref:    (string-ascii 64),
    regulatory-ts:     uint
  }
)

;; Lifecycle event log (up to 32 events per batch)
(define-map lifecycle-events
  { token-id: uint, event-index: uint }
  {
    actor:        principal,
    action:       (string-ascii 64),
    location:     (string-ascii 128),
    notes:        (string-ascii 256),
    temperature:  (optional int),   ;; tenths of C, e.g. 250 = 25.0C
    humidity:     (optional uint),  ;; percentage
    block-height: uint
  }
)

;; Event counter per token
(define-map event-count
  uint  ;; token-id
  uint  ;; number of events logged
)

;; Batch-id uniqueness index
(define-map batch-id-index
  (string-ascii 64)
  uint  ;; token-id
)

;; Recall registry
(define-map recall-registry
  uint  ;; token-id
  {
    recalled-by:  principal,
    reason:       (string-ascii 256),
    recall-class: uint,  ;; 1=Class I (life-threatening), 2=Class II, 3=Class III
    recall-ts:    uint,
    resolved:     bool
  }
)

;; Cold-chain temperature breach log (up to 16 breaches per batch)
(define-map temperature-breaches
  { token-id: uint, breach-index: uint }
  {
    reported-by:  principal,
    min-temp:     int,   ;; tenths of C
    max-temp:     int,
    duration:     uint,  ;; blocks
    location:     (string-ascii 128),
    block-height: uint
  }
)

(define-map breach-count
  uint  ;; token-id
  uint  ;; number of breaches
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (has-role (account principal) (role uint))
  (default-to
    false
    (get active (map-get? authorized-roles { account: account, role: role }))
  )
)

(define-private (is-authorized-actor)
  (or
    (is-contract-owner)
    (has-role tx-sender ROLE-MANUFACTURER)
    (has-role tx-sender ROLE-QA-INSPECTOR)
    (has-role tx-sender ROLE-DISTRIBUTOR)
    (has-role tx-sender ROLE-PHARMACY)
    (has-role tx-sender ROLE-REGULATOR)
  )
)

(define-private (batch-exists (token-id uint))
  (is-some (map-get? batch-metadata token-id))
)

(define-private (get-batch-status (token-id uint))
  (default-to u0 (get status (map-get? batch-metadata token-id)))
)

(define-private (is-batch-active (token-id uint))
  (let ((status (get-batch-status token-id)))
    (and
      (not (is-eq status STATUS-RECALLED))
      (not (is-eq status STATUS-EXPIRED))
      (not (is-eq status STATUS-DESTROYED))
    )
  )
)

(define-private (assert-not-paused)
  (if (var-get contract-paused)
    ERR-NOT-AUTHORIZED
    (ok true)
  )
)

(define-private (mint-batch-nft (recipient principal))
  (let ((new-id (+ (var-get last-token-id) u1)))
    (try! (nft-mint? pharma-batch new-id recipient))
    (var-set last-token-id new-id)
    (var-set total-supply (+ (var-get total-supply) u1))
    (ok new-id)
  )
)

;; Internal lifecycle event logger
(define-private (log-lifecycle-event-internal
    (token-id    uint)
    (action      (string-ascii 64))
    (location    (string-ascii 128))
    (notes       (string-ascii 256))
    (temperature (optional int))
    (humidity    (optional uint))
  )
  (let ((idx (default-to u0 (map-get? event-count token-id))))
    (asserts! (< idx u32) ERR-INVALID-PARAM)
    (map-set lifecycle-events
      { token-id: token-id, event-index: idx }
      {
        actor:        tx-sender,
        action:       action,
        location:     location,
        notes:        notes,
        temperature:  temperature,
        humidity:     humidity,
        block-height: stacks-block-height
      }
    )
    (map-set event-count token-id (+ idx u1))
    (ok true)
  )
)

;; Checks whether a status transition is permissible
(define-private (is-valid-transition (current uint) (next uint))
  (if (is-eq current STATUS-MANUFACTURED)
    (or (is-eq next STATUS-QA-APPROVED) (is-eq next STATUS-RECALLED))
    (if (is-eq current STATUS-QA-APPROVED)
      (or (is-eq next STATUS-IN-TRANSIT) (is-eq next STATUS-RECALLED))
      (if (is-eq current STATUS-IN-TRANSIT)
        (or (is-eq next STATUS-AT-WAREHOUSE)
            (is-eq next STATUS-AT-PHARMACY)
            (is-eq next STATUS-RECALLED)
            (is-eq next STATUS-EXPIRED))
        (if (is-eq current STATUS-AT-WAREHOUSE)
          (or (is-eq next STATUS-IN-TRANSIT)
              (is-eq next STATUS-AT-PHARMACY)
              (is-eq next STATUS-RECALLED)
              (is-eq next STATUS-EXPIRED))
          (if (is-eq current STATUS-AT-PHARMACY)
            (or (is-eq next STATUS-DISPENSED)
                (is-eq next STATUS-RECALLED)
                (is-eq next STATUS-EXPIRED))
            (if (is-eq current STATUS-DISPENSED)
              false  ;; terminal -- no further transitions
              (if (is-eq current STATUS-RECALLED)
                (is-eq next STATUS-DESTROYED)
                false
              )
            )
          )
        )
      )
    )
  )
)

(define-private (status-to-action (s uint))
  (if (is-eq s STATUS-MANUFACTURED)  "MANUFACTURED"
  (if (is-eq s STATUS-QA-APPROVED)   "QA-APPROVED"
  (if (is-eq s STATUS-IN-TRANSIT)    "IN-TRANSIT"
  (if (is-eq s STATUS-AT-WAREHOUSE)  "AT-WAREHOUSE"
  (if (is-eq s STATUS-AT-PHARMACY)   "AT-PHARMACY"
  (if (is-eq s STATUS-DISPENSED)     "DISPENSED"
  (if (is-eq s STATUS-RECALLED)      "RECALLED"
  (if (is-eq s STATUS-EXPIRED)       "EXPIRED"
  (if (is-eq s STATUS-DESTROYED)     "DESTROYED"
  "UNKNOWN"
  )))))))))
)

;; ============================================================
;; PUBLIC FUNCTIONS
;; ============================================================

;; --- Role Management (Contract Owner only) ---

(define-public (grant-role (account principal) (role uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (and (>= role u1) (<= role u6)) ERR-INVALID-PARAM)
    (asserts! (not (has-role account role)) ERR-ROLE-EXISTS)
    (map-set authorized-roles
      { account: account, role: role }
      { active: true, granted-by: tx-sender, granted-at: stacks-block-height }
    )
    (ok true)
  )
)

(define-public (revoke-role (account principal) (role uint))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (has-role account role) ERR-ROLE-NOT-FOUND)
    (map-set authorized-roles
      { account: account, role: role }
      { active: false, granted-by: tx-sender, granted-at: stacks-block-height }
    )
    (ok true)
  )
)

;; --- Batch Minting (Manufacturer or Owner) ---

(define-public (mint-batch
    (batch-id          (string-ascii 64))
    (drug-name         (string-ascii 128))
    (drug-code         (string-ascii 32))
    (expiry-date       uint)
    (quantity          uint)
    (dosage-form       (string-ascii 64))
    (strength          (string-ascii 32))
    (storage-condition (string-ascii 64))
    (country-of-origin (string-ascii 32))
    (lot-number        (string-ascii 32))
    (serial-number     (string-ascii 64))
    (metadata-uri      (string-ascii 256))
  )
  (begin
    (try! (assert-not-paused))
    (asserts!
      (or (is-contract-owner) (has-role tx-sender ROLE-MANUFACTURER))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (is-none (map-get? batch-id-index batch-id)) ERR-ALREADY-EXISTS)
    (asserts! (> quantity u0) ERR-INVALID-PARAM)
    (asserts! (> expiry-date stacks-block-height) ERR-INVALID-PARAM)
    (asserts! (> (len batch-id) u0) ERR-INVALID-PARAM)
    (asserts! (> (len drug-name) u0) ERR-INVALID-PARAM)

    (let ((token-id (try! (mint-batch-nft tx-sender))))
      (map-set batch-metadata token-id
        {
          batch-id:          batch-id,
          drug-name:         drug-name,
          drug-code:         drug-code,
          manufacturer:      tx-sender,
          manufacture-date:  stacks-block-height,
          expiry-date:       expiry-date,
          quantity:          quantity,
          dosage-form:       dosage-form,
          strength:          strength,
          storage-condition: storage-condition,
          country-of-origin: country-of-origin,
          lot-number:        lot-number,
          serial-number:     serial-number,
          metadata-uri:      metadata-uri,
          status:            STATUS-MANUFACTURED,
          transfer-locked:   false
        }
      )
      (map-set batch-verifications token-id
        {
          qa-approved:       false,
          qa-inspector:      none,
          qa-timestamp:      u0,
          regulatory-passed: false,
          regulator:         none,
          regulatory-ref:    "",
          regulatory-ts:     u0
        }
      )
      (map-set event-count token-id u0)
      (map-set breach-count token-id u0)
      (map-set batch-id-index batch-id token-id)
      (try! (log-lifecycle-event-internal
        token-id "MANUFACTURED" country-of-origin "Batch minted on-chain" none none
      ))
      (ok token-id)
    )
  )
)

;; --- QA Approval (QA Inspector or Owner) ---

(define-public (approve-batch-qa
    (token-id uint)
    (notes    (string-ascii 256))
  )
  (begin
    (try! (assert-not-paused))
    (asserts!
      (or (is-contract-owner) (has-role tx-sender ROLE-QA-INSPECTOR))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (asserts! (is-batch-active token-id) ERR-BATCH-RECALLED)
    (asserts! (is-eq (get-batch-status token-id) STATUS-MANUFACTURED) ERR-INVALID-STATUS)

    (let ((existing (unwrap! (map-get? batch-verifications token-id) ERR-NOT-FOUND)))
      (asserts! (not (get qa-approved existing)) ERR-ALREADY-VERIFIED)
      (map-set batch-verifications token-id
        (merge existing
          {
            qa-approved:  true,
            qa-inspector: (some tx-sender),
            qa-timestamp: stacks-block-height
          }
        )
      )
      (map-set batch-metadata token-id
        (merge (unwrap! (map-get? batch-metadata token-id) ERR-NOT-FOUND)
          { status: STATUS-QA-APPROVED }
        )
      )
      (try! (log-lifecycle-event-internal
        token-id "QA-APPROVED" "" notes none none
      ))
      (ok true)
    )
  )
)

;; --- Regulatory Approval (Regulator or Owner) ---

(define-public (regulatory-approve
    (token-id       uint)
    (regulatory-ref (string-ascii 64))
    (notes          (string-ascii 256))
  )
  (begin
    (try! (assert-not-paused))
    (asserts!
      (or (is-contract-owner) (has-role tx-sender ROLE-REGULATOR))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (asserts! (is-batch-active token-id) ERR-BATCH-RECALLED)

    (let ((existing (unwrap! (map-get? batch-verifications token-id) ERR-NOT-FOUND)))
      (asserts! (not (get regulatory-passed existing)) ERR-ALREADY-VERIFIED)
      (map-set batch-verifications token-id
        (merge existing
          {
            regulatory-passed: true,
            regulator:         (some tx-sender),
            regulatory-ref:    regulatory-ref,
            regulatory-ts:     stacks-block-height
          }
        )
      )
      (try! (log-lifecycle-event-internal
        token-id "REGULATORY-APPROVED" "" notes none none
      ))
      (ok true)
    )
  )
)

;; --- Generic Status Update (authorized actors) ---

(define-public (update-batch-status
    (token-id    uint)
    (new-status  uint)
    (location    (string-ascii 128))
    (notes       (string-ascii 256))
    (temperature (optional int))
    (humidity    (optional uint))
  )
  (begin
    (try! (assert-not-paused))
    (asserts! (is-authorized-actor) ERR-NOT-AUTHORIZED)
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (asserts! (is-batch-active token-id) ERR-BATCH-RECALLED)
    (asserts! (and (>= new-status u1) (<= new-status u9)) ERR-INVALID-PARAM)

    (let
      (
        (meta       (unwrap! (map-get? batch-metadata token-id) ERR-NOT-FOUND))
        (cur-status (get status meta))
      )
      (asserts! (is-valid-transition cur-status new-status) ERR-INVALID-STATUS)
      (map-set batch-metadata token-id (merge meta { status: new-status }))
      (try! (log-lifecycle-event-internal
        token-id (status-to-action new-status) location notes temperature humidity
      ))
      (ok true)
    )
  )
)

;; --- Recall (Owner, Manufacturer, or Regulator) ---

(define-public (recall-batch
    (token-id     uint)
    (reason       (string-ascii 256))
    (recall-class uint)
  )
  (begin
    (try! (assert-not-paused))
    (asserts!
      (or
        (is-contract-owner)
        (has-role tx-sender ROLE-MANUFACTURER)
        (has-role tx-sender ROLE-REGULATOR)
      )
      ERR-NOT-AUTHORIZED
    )
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (asserts! (is-batch-active token-id) ERR-BATCH-RECALLED)
    (asserts! (and (>= recall-class u1) (<= recall-class u3)) ERR-INVALID-PARAM)

    (let ((meta (unwrap! (map-get? batch-metadata token-id) ERR-NOT-FOUND)))
      (map-set batch-metadata token-id
        (merge meta { status: STATUS-RECALLED, transfer-locked: true })
      )
      (map-set recall-registry token-id
        {
          recalled-by:  tx-sender,
          reason:       reason,
          recall-class: recall-class,
          recall-ts:    stacks-block-height,
          resolved:     false
        }
      )
      (try! (log-lifecycle-event-internal
        token-id "RECALLED" "" reason none none
      ))
      (ok true)
    )
  )
)

;; Resolve a recall and mark batch destroyed after physical destruction
(define-public (resolve-recall (token-id uint) (notes (string-ascii 256)))
  (begin
    (asserts!
      (or (is-contract-owner) (has-role tx-sender ROLE-REGULATOR))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (asserts! (is-eq (get-batch-status token-id) STATUS-RECALLED) ERR-INVALID-STATUS)

    (let
      (
        (recall-info (unwrap! (map-get? recall-registry token-id) ERR-NOT-FOUND))
        (meta        (unwrap! (map-get? batch-metadata token-id) ERR-NOT-FOUND))
      )
      (map-set recall-registry token-id (merge recall-info { resolved: true }))
      (map-set batch-metadata token-id (merge meta { status: STATUS-DESTROYED }))
      (try! (log-lifecycle-event-internal
        token-id "DESTROYED" "" notes none none
      ))
      (ok true)
    )
  )
)

;; --- Temperature Breach Reporting (authorized actors) ---

(define-public (report-temperature-breach
    (token-id uint)
    (min-temp int)
    (max-temp int)
    (duration uint)
    (location (string-ascii 128))
  )
  (begin
    (try! (assert-not-paused))
    (asserts! (is-authorized-actor) ERR-NOT-AUTHORIZED)
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (asserts! (is-batch-active token-id) ERR-BATCH-RECALLED)

    (let ((idx (default-to u0 (map-get? breach-count token-id))))
      (asserts! (< idx u16) ERR-INVALID-PARAM)
      (map-set temperature-breaches
        { token-id: token-id, breach-index: idx }
        {
          reported-by:  tx-sender,
          min-temp:     min-temp,
          max-temp:     max-temp,
          duration:     duration,
          location:     location,
          block-height: stacks-block-height
        }
      )
      (map-set breach-count token-id (+ idx u1))
      (try! (log-lifecycle-event-internal
        token-id "TEMP-BREACH" location "Temperature excursion reported" (some max-temp) none
      ))
      (ok idx)
    )
  )
)

;; --- Custom Supply-Chain Event (authorized actors) ---

(define-public (log-supply-chain-event
    (token-id    uint)
    (action      (string-ascii 64))
    (location    (string-ascii 128))
    (notes       (string-ascii 256))
    (temperature (optional int))
    (humidity    (optional uint))
  )
  (begin
    (try! (assert-not-paused))
    (asserts! (is-authorized-actor) ERR-NOT-AUTHORIZED)
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (asserts! (is-batch-active token-id) ERR-BATCH-RECALLED)
    (asserts! (> (len action) u0) ERR-INVALID-PARAM)
    (log-lifecycle-event-internal token-id action location notes temperature humidity)
  )
)

;; --- NFT Transfer (sender must be tx-sender, batch must be unlocked) ---

(define-public (transfer (token-id uint) (sender principal) (recipient principal))
  (begin
    (try! (assert-not-paused))
    (asserts! (is-eq tx-sender sender) ERR-NOT-AUTHORIZED)
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (let ((meta (unwrap! (map-get? batch-metadata token-id) ERR-NOT-FOUND)))
      (asserts! (not (get transfer-locked meta)) ERR-TRANSFER-LOCKED)
      (asserts! (is-batch-active token-id) ERR-BATCH-RECALLED)
      (try! (nft-transfer? pharma-batch token-id sender recipient))
      (try! (log-lifecycle-event-internal
        token-id "TRANSFERRED" "" "NFT custody transferred" none none
      ))
      (ok true)
    )
  )
)

;; Lock / unlock NFT transfer (Owner or Regulator)
(define-public (set-transfer-lock (token-id uint) (locked bool))
  (begin
    (asserts!
      (or (is-contract-owner) (has-role tx-sender ROLE-REGULATOR))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (let ((meta (unwrap! (map-get? batch-metadata token-id) ERR-NOT-FOUND)))
      (map-set batch-metadata token-id (merge meta { transfer-locked: locked }))
      (ok true)
    )
  )
)

;; --- Metadata URI update (Owner or original Manufacturer) ---

(define-public (update-metadata-uri (token-id uint) (new-uri (string-ascii 256)))
  (begin
    (asserts! (batch-exists token-id) ERR-NOT-FOUND)
    (let ((meta (unwrap! (map-get? batch-metadata token-id) ERR-NOT-FOUND)))
      (asserts!
        (or (is-contract-owner) (is-eq tx-sender (get manufacturer meta)))
        ERR-NOT-AUTHORIZED
      )
      (asserts! (> (len new-uri) u0) ERR-INVALID-PARAM)
      (map-set batch-metadata token-id (merge meta { metadata-uri: new-uri }))
      (ok true)
    )
  )
)

;; --- Contract Administration (Owner only) ---

(define-public (pause-contract)
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-last-token-id)
  (ok (var-get last-token-id))
)

(define-read-only (get-total-supply)
  (ok (var-get total-supply))
)

(define-read-only (get-token-uri (token-id uint))
  (ok (some (default-to "" (get metadata-uri (map-get? batch-metadata token-id)))))
)

(define-read-only (get-owner (token-id uint))
  (ok (nft-get-owner? pharma-batch token-id))
)

(define-read-only (get-batch-metadata (token-id uint))
  (ok (map-get? batch-metadata token-id))
)

(define-read-only (get-batch-verifications (token-id uint))
  (ok (map-get? batch-verifications token-id))
)

(define-read-only (get-lifecycle-event (token-id uint) (event-index uint))
  (ok (map-get? lifecycle-events { token-id: token-id, event-index: event-index }))
)

(define-read-only (get-event-count (token-id uint))
  (ok (default-to u0 (map-get? event-count token-id)))
)

(define-read-only (get-recall-info (token-id uint))
  (ok (map-get? recall-registry token-id))
)

(define-read-only (get-temperature-breach (token-id uint) (breach-index uint))
  (ok (map-get? temperature-breaches { token-id: token-id, breach-index: breach-index }))
)

(define-read-only (get-breach-count (token-id uint))
  (ok (default-to u0 (map-get? breach-count token-id)))
)

(define-read-only (get-token-by-batch-id (batch-id (string-ascii 64)))
  (ok (map-get? batch-id-index batch-id))
)

(define-read-only (is-batch-recalled (token-id uint))
  (ok (is-eq (get-batch-status token-id) STATUS-RECALLED))
)

(define-read-only (is-batch-qa-approved (token-id uint))
  (ok
    (default-to false
      (get qa-approved (map-get? batch-verifications token-id))
    )
  )
)

(define-read-only (is-batch-expired-at-height (token-id uint) (check-height uint))
  (match (map-get? batch-metadata token-id)
    meta (ok (<= (get expiry-date meta) check-height))
    (err ERR-NOT-FOUND)
  )
)

(define-read-only (check-role (account principal) (role uint))
  (ok (has-role account role))
)

(define-read-only (is-paused)
  (ok (var-get contract-paused))
)

(define-read-only (get-contract-owner)
  (ok CONTRACT-OWNER)
)

;; Comprehensive authenticity check:
;; Confirms the NFT exists, is QA-approved, is not recalled,
;; and is not expired at the current block height.
(define-read-only (verify-batch-authenticity (token-id uint))
  (match (map-get? batch-metadata token-id)
    meta
    (let
      (
        (verif
          (default-to
            { qa-approved: false, qa-inspector: none, qa-timestamp: u0,
              regulatory-passed: false, regulator: none,
              regulatory-ref: "", regulatory-ts: u0 }
            (map-get? batch-verifications token-id)
          )
        )
        (not-recalled  (not (is-eq (get status meta) STATUS-RECALLED)))
        (not-expired   (> (get expiry-date meta) stacks-block-height))
        (not-destroyed (not (is-eq (get status meta) STATUS-DESTROYED)))
        (qa-ok         (get qa-approved verif))
      )
      (ok {
        authentic:         (and not-recalled not-expired not-destroyed qa-ok),
        batch-id:          (get batch-id meta),
        drug-name:         (get drug-name meta),
        status:            (get status meta),
        qa-approved:       (get qa-approved verif),
        regulatory-passed: (get regulatory-passed verif),
        expiry-date:       (get expiry-date meta),
        current-height:    stacks-block-height,
        manufacturer:      (get manufacturer meta)
      })
    )
    (err ERR-NOT-FOUND)
  )
)
