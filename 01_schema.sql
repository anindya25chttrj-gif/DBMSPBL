CREATE TABLE farmers (
    farmer_id           BIGSERIAL PRIMARY KEY,
    full_name           VARCHAR(120) NOT NULL,
    phone_number        VARCHAR(20)  NOT NULL UNIQUE,
    tax_id              VARCHAR(30)  UNIQUE,
    bank_account_ref    VARCHAR(64)  NOT NULL,
    verification_status VARCHAR(20)  NOT NULL DEFAULT 'PENDING'
                        CHECK (verification_status IN ('PENDING', 'VERIFIED', 'SUSPENDED', 'REJECTED')),
    verified_at         TIMESTAMPTZ,
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE TABLE buyers (
    buyer_id            BIGSERIAL PRIMARY KEY,
    business_name       VARCHAR(150) NOT NULL,
    contact_email       VARCHAR(120) NOT NULL UNIQUE,
    registration_status VARCHAR(20)  NOT NULL DEFAULT 'PENDING'
                        CHECK (registration_status IN ('PENDING', 'REGISTERED', 'REVOKED')),
    is_eligible         BOOLEAN      NOT NULL DEFAULT FALSE,
    credit_limit        NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (credit_limit >= 0),
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE TABLE produce_lots (
    lot_id              BIGSERIAL PRIMARY KEY,
    farmer_id           BIGINT       NOT NULL REFERENCES farmers(farmer_id),
    commodity           VARCHAR(80)  NOT NULL,
    total_quantity      NUMERIC(12,3) NOT NULL CHECK (total_quantity > 0),
    allocated_quantity  NUMERIC(12,3) NOT NULL DEFAULT 0.000 CHECK (allocated_quantity >= 0),
    unit                VARCHAR(20)  NOT NULL CHECK (unit IN ('KG', 'QUINTAL', 'TONNE', 'CRATE', 'BOX')),
    quality_grade       VARCHAR(15)  NOT NULL CHECK (quality_grade IN ('GRADE_A', 'GRADE_B', 'GRADE_C', 'EXPORT')),
    reserve_price       NUMERIC(14,2) NOT NULL CHECK (reserve_price > 0),
    approval_status     VARCHAR(20)  NOT NULL DEFAULT 'DRAFT'
                        CHECK (approval_status IN ('DRAFT', 'PENDING_INSPECTION', 'APPROVED', 'REJECTED')),
    availability_status VARCHAR(20)  NOT NULL DEFAULT 'AVAILABLE'
                        CHECK (availability_status IN ('AVAILABLE', 'IN_AUCTION', 'SOLD', 'UNSOLD', 'WITHDRAWN')),
    created_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    -- Rule 8: Allocated quantity can never exceed total lot quantity
    CONSTRAINT chk_lot_quantity_bound CHECK (allocated_quantity <= total_quantity)
);

CREATE TABLE auctions (
    auction_id              BIGSERIAL PRIMARY KEY,
    lot_id                  BIGINT       NOT NULL REFERENCES produce_lots(lot_id),
    start_time              TIMESTAMPTZ  NOT NULL,
    scheduled_close_time    TIMESTAMPTZ  NOT NULL,
    effective_close_time    TIMESTAMPTZ  NOT NULL,
    min_bid_increment       NUMERIC(12,2) NOT NULL CHECK (min_bid_increment > 0),
    -- Rule 6: Documented auto-extension parameters (e.g., bid in last 60s extends by 120s)
    extension_Rule_enabled  BOOLEAN      NOT NULL DEFAULT TRUE,
    extension_window_sec    INT          NOT NULL DEFAULT 60 CHECK (extension_window_sec >= 0),
    extension_duration_sec  INT          NOT NULL DEFAULT 120 CHECK (extension_duration_sec >= 0),
    current_highest_bid     NUMERIC(14,2),
    winning_bid_id          BIGINT,      -- FK added after bids table creation
    status                  VARCHAR(25)  NOT NULL DEFAULT 'SCHEDULED'
                            CHECK (status IN ('SCHEDULED', 'LIVE', 'CLOSED_SOLD', 'CLOSED_NO_WINNER', 'CANCELLED')),
    created_at              TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    CONSTRAINT chk_auction_times CHECK (
        scheduled_close_time > start_time
        AND effective_close_time >= scheduled_close_time
    )
);

CREATE TABLE bids (
    bid_id          BIGSERIAL PRIMARY KEY,
    auction_id      BIGINT        NOT NULL REFERENCES auctions(auction_id),
    buyer_id        BIGINT        NOT NULL REFERENCES buyers(buyer_id),
    bid_amount      NUMERIC(14,2) NOT NULL CHECK (bid_amount > 0),
    bid_time        TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    bid_status      VARCHAR(25)   NOT NULL DEFAULT 'VALID'
                    CHECK (bid_status IN ('VALID', 'REJECTED_LATE', 'REJECTED_LOW', 'REJECTED_INELIGIBLE', 'WINNING')),
    rejection_note  TEXT
);

ALTER TABLE auctions
    ADD CONSTRAINT fk_auctions_winning_bid
    FOREIGN KEY (winning_bid_id) REFERENCES bids(bid_id);

CREATE TABLE lot_allocations (
    allocation_id       BIGSERIAL PRIMARY KEY,
    lot_id              BIGINT        NOT NULL REFERENCES produce_lots(lot_id),
    auction_id          BIGINT        NOT NULL UNIQUE REFERENCES auctions(auction_id),
    buyer_id            BIGINT        NOT NULL REFERENCES buyers(buyer_id),
    winning_bid_id      BIGINT        NOT NULL UNIQUE REFERENCES bids(bid_id),
    allocated_quantity  NUMERIC(12,3) NOT NULL CHECK (allocated_quantity > 0),
    allocation_status   VARCHAR(20)   NOT NULL DEFAULT 'ALLOCATED'
                        CHECK (allocation_status IN ('ALLOCATED', 'FULFILLED', 'CANCELLED')),
    allocated_at        TIMESTAMPTZ   NOT NULL DEFAULT NOW()
);


CREATE TABLE invoices (
    invoice_id          BIGSERIAL PRIMARY KEY,
    allocation_id       BIGINT        NOT NULL UNIQUE REFERENCES lot_allocations(allocation_id),
    buyer_id            BIGINT        NOT NULL REFERENCES buyers(buyer_id),
    winning_bid_amount  NUMERIC(14,2) NOT NULL CHECK (winning_bid_amount > 0),
    platform_fee        NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (platform_fee >= 0),
    tax_amount          NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (tax_amount >= 0),
    approved_adjustment NUMERIC(14,2) NOT NULL DEFAULT 0.00,
    total_payable       NUMERIC(14,2) NOT NULL,
    invoice_status      VARCHAR(20)   NOT NULL DEFAULT 'ISSUED'
                        CHECK (invoice_status IN ('ISSUED', 'PARTIALLY_PAID', 'PAID', 'DEFAULTED')),
    issued_at           TIMESTAMPTZ   NOT NULL DEFAULT NOW(),
    due_date            TIMESTAMPTZ   NOT NULL,
    -- Rule 9: Invoice total must strictly match components
    CONSTRAINT chk_invoice_math CHECK (
        total_payable = winning_bid_amount + platform_fee + tax_amount + approved_adjustment
        AND total_payable >= 0
    )
);

CREATE TABLE payments (
    payment_id          BIGSERIAL PRIMARY KEY,
    invoice_id          BIGINT        NOT NULL REFERENCES invoices(invoice_id),
    amount_paid         NUMERIC(14,2) NOT NULL CHECK (amount_paid > 0),
    payment_method      VARCHAR(30)   NOT NULL CHECK (payment_method IN ('NEFT', 'RTGS', 'UPI', 'ESCROW_WALLET')),
    transaction_ref     VARCHAR(80)   NOT NULL UNIQUE,
    payment_status      VARCHAR(20)   NOT NULL DEFAULT 'COMPLETED'
                        CHECK (payment_status IN ('PENDING', 'COMPLETED', 'FAILED', 'REFUNDED')),
    paid_at             TIMESTAMPTZ   NOT NULL DEFAULT NOW()
);

CREATE TABLE farmer_settlements (
    settlement_id        BIGSERIAL PRIMARY KEY,
    lot_id               BIGINT        NOT NULL UNIQUE REFERENCES produce_lots(lot_id),
    farmer_id            BIGINT        NOT NULL REFERENCES farmers(farmer_id),
    invoice_id           BIGINT        NOT NULL UNIQUE REFERENCES invoices(invoice_id),
    gross_winning_amount NUMERIC(14,2) NOT NULL CHECK (gross_winning_amount > 0),
    commission_fee       NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (commission_fee >= 0),
    tax_withheld         NUMERIC(14,2) NOT NULL DEFAULT 0.00 CHECK (tax_withheld >= 0),
    approved_adjustment  NUMERIC(14,2) NOT NULL DEFAULT 0.00,
    net_payout_amount    NUMERIC(14,2) NOT NULL,
    settlement_status    VARCHAR(20)   NOT NULL DEFAULT 'PENDING'
                         CHECK (settlement_status IN ('PENDING', 'PROCESSING', 'SETTLED', 'ON_HOLD')),
    settled_at           TIMESTAMPTZ,
    -- Rule 9: Settlement payout must strictly match winning bid minus deductions plus adjustments
    CONSTRAINT chk_settlement_math CHECK (
        net_payout_amount = gross_winning_amount - commission_fee - tax_withheld + approved_adjustment
        AND net_payout_amount >= 0
    )
);

CREATE TABLE audit_logs (
    audit_id        BIGSERIAL PRIMARY KEY,
    entity_table    VARCHAR(50)  NOT NULL,
    record_id       VARCHAR(64)  NOT NULL,
    operation       VARCHAR(10)  NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')),
    old_state       JSONB,
    new_state       JSONB,
    actor_user       VARCHAR(80)  NOT NULL DEFAULT CURRENT_USER,
    logged_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_bids_auction_valid ON bids(auction_id, bid_amount DESC) WHERE bid_status = 'VALID';
CREATE INDEX idx_audit_entity_record ON audit_logs(entity_table, record_id, logged_at DESC);