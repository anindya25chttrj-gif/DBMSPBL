CREATE OR REPLACE FUNCTION trg_enforce_lot_and_auction_gates()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_farmer_status VARCHAR(20);
    v_lot_approval  VARCHAR(20);
    v_lot_avail     VARCHAR(20);
BEGIN
    IF TG_TABLE_NAME = 'produce_lots' THEN
        SELECT verification_status INTO v_farmer_status
        FROM farmers WHERE farmer_id = NEW.farmer_id;

        IF v_farmer_status IS DISTINCT FROM 'VERIFIED' THEN
            RAISE EXCEPTION 'Rule 3 Violation: Farmer % is not VERIFIED (current status: %).',
                NEW.farmer_id, v_farmer_status;
        END IF;
        RETURN NEW;

    ELSIF TG_TABLE_NAME = 'auctions' THEN
        SELECT approval_status, availability_status
        INTO v_lot_approval, v_lot_avail
        FROM produce_lots WHERE lot_id = NEW.lot_id FOR UPDATE;

        IF v_lot_approval IS DISTINCT FROM 'APPROVED' THEN
            RAISE EXCEPTION 'Rule 3 Violation: Lot % must be APPROVED before entering an auction.', NEW.lot_id;
        END IF;

        IF TG_OP = 'INSERT' AND v_lot_avail IS DISTINCT FROM 'AVAILABLE' THEN
            RAISE EXCEPTION 'Rule 3/8 Violation: Lot % is not AVAILABLE (status: %).', NEW.lot_id, v_lot_avail;
        END IF;

        IF TG_OP = 'INSERT' THEN
            UPDATE produce_lots SET availability_status = 'IN_AUCTION', updated_at = NOW()
            WHERE lot_id = NEW.lot_id;
        END IF;
        RETURN NEW;
    END IF;
END;
$$;

CREATE TRIGGER biu_produce_lots_gate
BEFORE INSERT OR UPDATE ON produce_lots
FOR EACH ROW EXECUTE FUNCTION trg_enforce_lot_and_auction_gates();

CREATE TRIGGER bi_auctions_gate
BEFORE INSERT ON auctions
FOR EACH ROW EXECUTE FUNCTION trg_enforce_lot_and_auction_gates();
CREATE OR REPLACE FUNCTION trg_enforce_lot_and_auction_gates()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_farmer_status VARCHAR(20);
    v_lot_approval  VARCHAR(20);
    v_lot_avail     VARCHAR(20);
BEGIN
    IF TG_TABLE_NAME = 'produce_lots' THEN
        SELECT verification_status INTO v_farmer_status
        FROM farmers WHERE farmer_id = NEW.farmer_id;

        IF v_farmer_status IS DISTINCT FROM 'VERIFIED' THEN
            RAISE EXCEPTION 'Rule 3 Violation: Farmer % is not VERIFIED (current status: %).',
                NEW.farmer_id, v_farmer_status;
        END IF;
        RETURN NEW;

    ELSIF TG_TABLE_NAME = 'auctions' THEN
        SELECT approval_status, availability_status
        INTO v_lot_approval, v_lot_avail
        FROM produce_lots WHERE lot_id = NEW.lot_id FOR UPDATE;

        IF v_lot_approval IS DISTINCT FROM 'APPROVED' THEN
            RAISE EXCEPTION 'Rule 3 Violation: Lot % must be APPROVED before entering an auction.', NEW.lot_id;
        END IF;

        IF TG_OP = 'INSERT' AND v_lot_avail IS DISTINCT FROM 'AVAILABLE' THEN
            RAISE EXCEPTION 'Rule 3/8 Violation: Lot % is not AVAILABLE (status: %).', NEW.lot_id, v_lot_avail;
        END IF;

        IF TG_OP = 'INSERT' THEN
            UPDATE produce_lots SET availability_status = 'IN_AUCTION', updated_at = NOW()
            WHERE lot_id = NEW.lot_id;
        END IF;
        RETURN NEW;
    END IF;
END;
$$;

CREATE OR REPLACE PROCEDURE place_bid(
    p_auction_id BIGINT,
    p_buyer_id   BIGINT,
    p_bid_amount NUMERIC(14,2),
    p_bid_time   TIMESTAMPTZ DEFAULT NOW()
)
LANGUAGE plpgsql AS $$
DECLARE
    v_auc           auctions%ROWTYPE;
    v_reg_status    VARCHAR(20);
    v_is_eligible   BOOLEAN;
    v_min_required  NUMERIC(14,2);
    v_reserve_price NUMERIC(14,2);
BEGIN
    -- Lock auction row to prevent race conditions during concurrent bidding
    SELECT * INTO v_auc FROM auctions WHERE auction_id = p_auction_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Auction % does not exist.', p_auction_id;
    END IF;

    -- Rule 4: Validate buyer registration and eligibility
    SELECT registration_status, is_eligible INTO v_reg_status, v_is_eligible
    FROM buyers WHERE buyer_id = p_buyer_id;

    IF v_reg_status IS DISTINCT FROM 'REGISTERED' OR v_is_eligible IS NOT TRUE THEN
        INSERT INTO bids(auction_id, buyer_id, bid_amount, bid_time, bid_status, rejection_note)
        VALUES (p_auction_id, p_buyer_id, p_bid_amount, p_bid_time, 'REJECTED_INELIGIBLE',
                'Rule 4: Buyer not registered or eligible.');
        RETURN;
    END IF;

    -- Rule 4 & Rule 6: Validate auction window and closing time
    IF v_auc.status <> 'LIVE' OR p_bid_time < v_auc.start_time OR p_bid_time > v_auc.effective_close_time THEN
        INSERT INTO bids(auction_id, buyer_id, bid_amount, bid_time, bid_status, rejection_note)
        VALUES (p_auction_id, p_buyer_id, p_bid_amount, p_bid_time, 'REJECTED_LATE',
                'Rule 6: Bid submitted outside active auction window.');
        RETURN;
    END IF;

    -- Rule 5: Bid must exceed current valid bid by at least min_bid_increment
    SELECT reserve_price INTO v_reserve_price FROM produce_lots WHERE lot_id = v_auc.lot_id;

    IF v_auc.current_highest_bid IS NULL THEN
        v_min_required := v_reserve_price; -- Opening bid must at least meet reserve (or configured floor)
    ELSE
        v_min_required := v_auc.current_highest_bid + v_auc.min_bid_increment;
    END IF;

    IF p_bid_amount < v_min_required THEN
        INSERT INTO bids(auction_id, buyer_id, bid_amount, bid_time, bid_status, rejection_note)
        VALUES (p_auction_id, p_buyer_id, p_bid_amount, p_bid_time, 'REJECTED_LOW',
                FORMAT('Rule 5: Minimum required bid is %s', v_min_required));
        RETURN;
    END IF;

    -- Record valid bid
    INSERT INTO bids(auction_id, buyer_id, bid_amount, bid_time, bid_status)
    VALUES (p_auction_id, p_buyer_id, p_bid_amount, p_bid_time, 'VALID');

    -- Rule 6: Apply documented extension rule if bid arrives within extension_window_sec of close
    IF v_auc.extension_rule_enabled
       AND (v_auc.effective_close_time - p_bid_time) <= make_interval(secs => v_auc.extension_window_sec) THEN
        UPDATE auctions
        SET current_highest_bid = p_bid_amount,
            effective_close_time = effective_close_time + make_interval(secs => v_auc.extension_duration_sec)
        WHERE auction_id = p_auction_id;
    ELSE
        UPDATE auctions
        SET current_highest_bid = p_bid_amount
        WHERE auction_id = p_auction_id;
    END IF;
END;
$$;
CREATE OR REPLACE PROCEDURE close_auction_and_settle(
    p_auction_id            BIGINT,
    p_buyer_fee_rate        NUMERIC(5,4) DEFAULT 0.0200, -- 2% platform fee
    p_buyer_tax_rate        NUMERIC(5,4) DEFAULT 0.0500, -- 5% GST/tax
    p_farmer_comm_rate      NUMERIC(5,4) DEFAULT 0.0150, -- 1.5% commission
    p_farmer_tds_rate       NUMERIC(5,4) DEFAULT 0.0100, -- 1% tax withheld
    p_buyer_adjustment      NUMERIC(14,2) DEFAULT 0.00,
    p_farmer_adjustment     NUMERIC(14,2) DEFAULT 0.00
)
LANGUAGE plpgsql AS $$
DECLARE
    v_auc           auctions%ROWTYPE;
    v_lot           produce_lots%ROWTYPE;
    v_win_bid       bids%ROWTYPE;
    v_avail_qty     NUMERIC(12,3);
    v_alloc_id      BIGINT;
    v_inv_id        BIGINT;
    v_fee           NUMERIC(14,2);
    v_tax           NUMERIC(14,2);
    v_comm          NUMERIC(14,2);
    v_tds           NUMERIC(14,2);
BEGIN
    SELECT * INTO v_auc FROM auctions WHERE auction_id = p_auction_id FOR UPDATE;
    SELECT * INTO v_lot FROM produce_lots WHERE lot_id = v_auc.lot_id FOR UPDATE;

    IF v_auc.status <> 'LIVE' THEN
        RAISE EXCEPTION 'Auction % is not LIVE (status: %).', p_auction_id, v_auc.status;
    END IF;

    IF NOW() < v_auc.effective_close_time THEN
        RAISE EXCEPTION 'Auction % cannot close before effective_close_time (%).',
            p_auction_id, v_auc.effective_close_time;
    END IF;

    -- Rule 7: Find highest valid bid that satisfies reserve price
    SELECT * INTO v_win_bid
    FROM bids
    WHERE auction_id = p_auction_id
      AND bid_status = 'VALID'
      AND bid_amount >= v_lot.reserve_price
    ORDER BY bid_amount DESC, bid_time ASC
    LIMIT 1
    FOR UPDATE;

    IF NOT FOUND THEN
        -- No valid bid met the reserve price
        UPDATE auctions SET status = 'CLOSED_NO_WINNER' WHERE auction_id = p_auction_id;
        UPDATE produce_lots SET availability_status = 'UNSOLD', updated_at = NOW() WHERE lot_id = v_lot.lot_id;
        RETURN;
    END IF;

    -- Rule 8: Verify lot has sufficient unallocated quantity
    v_avail_qty := v_lot.total_quantity - v_lot.allocated_quantity;
    IF v_avail_qty <= 0 THEN
        RAISE EXCEPTION 'Rule 8 Violation: Lot % has no remaining available quantity.', v_lot.lot_id;
    END IF;

    -- Mark winning bid and close auction
    UPDATE bids SET bid_status = 'WINNING' WHERE bid_id = v_win_bid.bid_id;
    UPDATE auctions
    SET status = 'CLOSED_SOLD', winning_bid_id = v_win_bid.bid_id
    WHERE auction_id = p_auction_id;

    -- Rule 8: Allocate lot and update allocated_quantity
    INSERT INTO lot_allocations(lot_id, auction_id, buyer_id, winning_bid_id, allocated_quantity)
    VALUES (v_lot.lot_id, p_auction_id, v_win_bid.buyer_id, v_win_bid.bid_id, v_avail_qty)
    RETURNING allocation_id INTO v_alloc_id;

    UPDATE produce_lots
    SET allocated_quantity = allocated_quantity + v_avail_qty,
        availability_status = 'SOLD',
        updated_at = NOW()
    WHERE lot_id = v_lot.lot_id;

    -- Rule 9: Compute and create Buyer Invoice
    v_fee := ROUND(v_win_bid.bid_amount * p_buyer_fee_rate, 2);
    v_tax := ROUND(v_win_bid.bid_amount * p_buyer_tax_rate, 2);

    INSERT INTO invoices(
        allocation_id, buyer_id, winning_bid_amount,
        platform_fee, tax_amount, approved_adjustment,
        total_payable, due_date
    )
    VALUES (
        v_alloc_id, v_win_bid.buyer_id, v_win_bid.bid_amount,
        v_fee, v_tax, p_buyer_adjustment,
        v_win_bid.bid_amount + v_fee + v_tax + p_buyer_adjustment,
        NOW() + INTERVAL '48 hours'
    )
    RETURNING invoice_id INTO v_inv_id;

    -- Rule 9: Compute and create Farmer Settlement
    v_comm := ROUND(v_win_bid.bid_amount * p_farmer_comm_rate, 2);
    v_tds  := ROUND(v_win_bid.bid_amount * p_farmer_tds_rate, 2);

    INSERT INTO farmer_settlements(
        lot_id, farmer_id, invoice_id, gross_winning_amount,
        commission_fee, tax_withheld, approved_adjustment,
        net_payout_amount
    )
    VALUES (
        v_lot.lot_id, v_lot.farmer_id, v_inv_id, v_win_bid.bid_amount,
        v_comm, v_tds, p_farmer_adjustment,
        v_win_bid.bid_amount - v_comm - v_tds + p_farmer_adjustment
    );
END;
$$;
CREATE OR REPLACE FUNCTION trg_record_audit_log()
RETURNS TRIGGER LANGUAGE plpgsql AS $$
DECLARE
    v_pk_col TEXT := TG_ARGV[0];
    v_rec_id TEXT;
BEGIN
    IF TG_OP = 'DELETE' THEN
        v_rec_id := to_jsonb(OLD)->>v_pk_col;
        INSERT INTO audit_logs(entity_table, record_id, operation, old_state, new_state)
        VALUES (TG_TABLE_NAME, v_rec_id, 'DELETE', to_jsonb(OLD), NULL);
        RETURN OLD;
    ELSIF TG_OP = 'UPDATE' THEN
        v_rec_id := to_jsonb(NEW)->>v_pk_col;
        INSERT INTO audit_logs(entity_table, record_id, operation, old_state, new_state)
        VALUES (TG_TABLE_NAME, v_rec_id, 'UPDATE', to_jsonb(OLD), to_jsonb(NEW));
        RETURN NEW;
    ELSIF TG_OP = 'INSERT' THEN
        v_rec_id := to_jsonb(NEW)->>v_pk_col;
        INSERT INTO audit_logs(entity_table, record_id, operation, old_state, new_state)
        VALUES (TG_TABLE_NAME, v_rec_id, 'INSERT', NULL, to_jsonb(NEW));
        RETURN NEW;
    END IF;
END;
$$;

-- Attach audit triggers to all 7 required entities (Rule 10)
CREATE TRIGGER audit_produce_lots AFTER INSERT OR UPDATE OR DELETE ON produce_lots
FOR EACH ROW EXECUTE FUNCTION trg_record_audit_log('lot_id');

CREATE TRIGGER audit_auctions AFTER INSERT OR UPDATE OR DELETE ON auctions
FOR EACH ROW EXECUTE FUNCTION trg_record_audit_log('auction_id');

CREATE TRIGGER audit_bids AFTER INSERT OR UPDATE OR DELETE ON bids
FOR EACH ROW EXECUTE FUNCTION trg_record_audit_log('bid_id');

CREATE TRIGGER audit_allocations AFTER INSERT OR UPDATE OR DELETE ON lot_allocations
FOR EACH ROW EXECUTE FUNCTION trg_record_audit_log('allocation_id');

CREATE TRIGGER audit_invoices AFTER INSERT OR UPDATE OR DELETE ON invoices
FOR EACH ROW EXECUTE FUNCTION trg_record_audit_log('invoice_id');

CREATE TRIGGER audit_payments AFTER INSERT OR UPDATE OR DELETE ON payments
FOR EACH ROW EXECUTE FUNCTION trg_record_audit_log('payment_id');

CREATE TRIGGER audit_settlements AFTER INSERT OR UPDATE OR DELETE ON farmer_settlements
FOR EACH ROW EXECUTE FUNCTION trg_record_audit_log('settlement_id');