-- psql -v scale=N : N x 10,000 orders. Scale 100 is about 0.6 GB.
INSERT INTO shop.customers (email, full_name, preferences, created_at)
SELECT 'customer' || g || '@example.com', 'Customer ' || g,
       jsonb_build_object('newsletter', g % 2 = 0, 'lang', (ARRAY['en', 'hi', 'kn'])[1 + g % 3]),
       timestamptz '2024-01-01 00:00+00' + g * interval '1 minute'
FROM generate_series(1, greatest(1000, :scale * 1000)) g;

INSERT INTO shop.products (sku, price, weight_kg, tags, thumbnail)
SELECT 'SKU-' || lpad(g::text, 6, '0'), round((1 + random() * 500)::numeric, 2), random() * 20,
       ARRAY['cat' || g % 10, 'naïve-ü-₹'], decode(md5(g::text), 'hex')
FROM generate_series(1, 500) g;

INSERT INTO shop.orders (customer_id, status, ordered_at, updated_at)
SELECT 1 + g % greatest(1000, :scale * 1000), (ARRAY['paid', 'shipped', 'cancelled'])[1 + g % 3]::shop.order_status,
       ts, ts + interval '1 day'
FROM generate_series(1, :scale * 10000) g, LATERAL (SELECT timestamptz '2025-01-01 00:00+00' + g * interval '47 seconds' AS ts) x;

INSERT INTO shop.order_items
SELECT o.order_id, l, 1 + (o.order_id * l) % 500, 1 + (o.order_id + l) % 5, round((1 + random() * 500)::numeric, 2)
FROM shop.orders o, generate_series(1, 3) l;

INSERT INTO shop.order_events (order_id, event, created_at) SELECT order_id, 'paid', ordered_at FROM shop.orders;
REFRESH MATERIALIZED VIEW shop.product_sales;
ANALYZE;
