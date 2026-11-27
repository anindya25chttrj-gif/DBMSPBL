CALL place_bid(
    p_auction_id := (SELECT auction_id FROM auctions WHERE status = 'LIVE' LIMIT 1),
    p_buyer_id   := (SELECT buyer_id FROM buyers WHERE contact_email = 'procurement@freshmart.com'),
    p_bid_amount := 130000.00
);

UPDATE auctions SET effective_close_time = NOW() - INTERVAL '1 minute' WHERE status = 'LIVE';


CALL close_auction_and_settle(
    p_auction_id := (SELECT auction_id FROM auctions WHERE status = 'LIVE' LIMIT 1)
);