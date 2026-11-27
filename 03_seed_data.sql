
INSERT INTO farmers (full_name, phone_number, tax_id, bank_account_ref, verification_status, verified_at)
VALUES 
    ('Ramesh Patel', '+91-9876543210', 'ABCDE1234F', 'SBIN000123456789', 'VERIFIED', NOW() - INTERVAL '10 days'),
    ('Sunita Sharma', '+91-8765432109', 'VWXYZ9876Q', 'HDFC000987654321', 'VERIFIED', NOW() - INTERVAL '5 days');

INSERT INTO buyers (business_name, contact_email, registration_status, is_eligible, credit_limit)
VALUES 
    ('FreshMart Agritech', 'procurement@freshmart.com', 'REGISTERED', TRUE, 500000.00),
    ('Global Exports Ltd', 'bids@globalexports.in', 'REGISTERED', TRUE, 1000000.00);

INSERT INTO produce_lots (
    farmer_id, commodity, total_quantity, unit, quality_grade, 
    reserve_price, approval_status, availability_status
)
VALUES 
    (
        (SELECT farmer_id FROM farmers WHERE phone_number = '+91-9876543210'), 
        'Red Onions', 50.000, 'QUINTAL', 'GRADE_A', 
        125000.00, 'APPROVED', 'AVAILABLE'
    ),
    (
        (SELECT farmer_id FROM farmers WHERE phone_number = '+91-8765432109'), 
        'Alphonso Mangoes', 200.000, 'BOX', 'EXPORT', 
        300000.00, 'APPROVED', 'AVAILABLE'
    );
INSERT INTO auctions (
    lot_id, start_time, scheduled_close_time, effective_close_time, 
    min_bid_increment, status
)
VALUES (
    (SELECT lot_id FROM produce_lots WHERE commodity = 'Red Onions' LIMIT 1),
    NOW() - INTERVAL '1 hour', 
    NOW() + INTERVAL '2 hours', 
    NOW() + INTERVAL '2 hours', 
    1000.00, 
    'LIVE'
);

INSERT INTO auctions (
    lot_id, start_time, scheduled_close_time, effective_close_time, 
    min_bid_increment, status
)
VALUES (
    (SELECT lot_id FROM produce_lots WHERE commodity = 'Alphonso Mangoes' LIMIT 1),
    NOW() + INTERVAL '1 day', 
    NOW() + INTERVAL '1 day 4 hours', 
    NOW() + INTERVAL '1 day 4 hours', 
    5000.00, 
    'SCHEDULED'
);