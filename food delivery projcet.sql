-- Food Delivery System (MySQL 8.0+)
-- Creates DB, schema, sample data, and stored procedures for placing & tracking orders.

-- ----------------------------------------------------------------
-- 1) Create database and use it
-- ----------------------------------------------------------------
DROP DATABASE IF EXISTS food_delivery;
CREATE DATABASE food_delivery CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE food_delivery;

-- ----------------------------------------------------------------
-- 2) Tables
-- ----------------------------------------------------------------

-- users: customers, owners, admin
CREATE TABLE users (
  id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  name VARCHAR(150) NOT NULL,
  email VARCHAR(255) NOT NULL UNIQUE,
  password_hash VARCHAR(255) NOT NULL, -- store bcrypt/hash
  role ENUM('customer','owner','admin') NOT NULL DEFAULT 'customer',
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
) ENGINE=InnoDB;

-- restaurants
CREATE TABLE restaurants (
  id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  owner_id BIGINT UNSIGNED NOT NULL,
  name VARCHAR(255) NOT NULL,
  address VARCHAR(500),
  cuisine VARCHAR(100),
  is_active TINYINT(1) DEFAULT 1,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  CONSTRAINT fk_rest_owner FOREIGN KEY (owner_id) REFERENCES users(id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- menu items
CREATE TABLE menu_items (
  id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  restaurant_id BIGINT UNSIGNED NOT NULL,
  name VARCHAR(255) NOT NULL,
  description TEXT,
  price DECIMAL(10,2) NOT NULL CHECK (price >= 0),
  image_url VARCHAR(1000),
  available TINYINT(1) DEFAULT 1,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  CONSTRAINT fk_menu_rest FOREIGN KEY (restaurant_id) REFERENCES restaurants(id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- orders header
CREATE TABLE orders (
  id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  customer_id BIGINT UNSIGNED NOT NULL,
  restaurant_id BIGINT UNSIGNED NOT NULL,
  total_amount DECIMAL(12,2) NOT NULL DEFAULT 0,
  status ENUM('Pending','Preparing','Out for Delivery','Delivered','Cancelled') NOT NULL DEFAULT 'Pending',
  delivery_address VARCHAR(1000),
  placed_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  CONSTRAINT fk_order_customer FOREIGN KEY (customer_id) REFERENCES users(id) ON DELETE SET NULL,
  CONSTRAINT fk_order_rest FOREIGN KEY (restaurant_id) REFERENCES restaurants(id) ON DELETE SET NULL
) ENGINE=InnoDB;

-- order items
CREATE TABLE order_items (
  id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  order_id BIGINT UNSIGNED NOT NULL,
  menu_item_id BIGINT UNSIGNED NOT NULL,
  qty INT UNSIGNED NOT NULL DEFAULT 1,
  unit_price DECIMAL(10,2) NOT NULL, -- price at time of order
  line_total DECIMAL(12,2) GENERATED ALWAYS AS (unit_price * qty) VIRTUAL,
  created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT fk_orderitem_order FOREIGN KEY (order_id) REFERENCES orders(id) ON DELETE CASCADE,
  CONSTRAINT fk_orderitem_menu FOREIGN KEY (menu_item_id) REFERENCES menu_items(id) ON DELETE RESTRICT
) ENGINE=InnoDB;

-- optional: indexes to speed lookups
CREATE INDEX idx_menu_rest ON menu_items(restaurant_id);
CREATE INDEX idx_orders_customer ON orders(customer_id);
CREATE INDEX idx_orders_rest ON orders(restaurant_id);
CREATE INDEX idx_orderitems_order ON order_items(order_id);

-- ----------------------------------------------------------------
-- 3) Sample seed data
-- ----------------------------------------------------------------

-- Users (password_hash is placeholder)
INSERT INTO users (name, email, password_hash, role) VALUES
('Alice Customer', 'alice@example.com', '$2y$10$alicehash', 'customer'),
('Bob Owner', 'bob@example.com', '$2y$10$bobhash', 'owner'),
('Carol Owner', 'carol@example.com', '$2y$10$carolhash', 'owner'),
('Admin', 'admin@example.com', '$2y$10$adminhash', 'admin');

-- Restaurants
INSERT INTO restaurants (owner_id, name, address, cuisine) VALUES
(2, 'Bob\'s Burgers', '12 Burger Lane, Foodsville', 'Fast Food'),
(3, 'Carol\'s Curry', '88 Spice Road, Foodsville', 'Indian');

-- Menu items for Bob's Burgers (restaurant_id = 1)
INSERT INTO menu_items (restaurant_id, name, description, price, image_url) VALUES
(1, 'Classic Burger', 'Beef patty, lettuce, tomato, cheese', 149.00, NULL),
(1, 'Fries (Large)', 'Crispy golden fries', 59.00, NULL),
(1, 'Chocolate Shake', 'Rich chocolate milkshake', 99.00, NULL);

-- Menu items for Carol's Curry (restaurant_id = 2)
INSERT INTO menu_items (restaurant_id, name, description, price, image_url) VALUES
(2, 'Butter Chicken', 'Creamy tomato-based chicken curry', 229.00, NULL),
(2, 'Garlic Naan', 'Freshly baked naan with garlic', 49.00, NULL),
(2, 'Basmati Rice', 'Steamed basmati rice', 39.00, NULL);

-- ----------------------------------------------------------------
-- 4) Stored procedure: place_order using JSON items
--    items_json example: '[{"menu_item_id":1,"qty":2},{"menu_item_id":2,"qty":1}]'
-- ----------------------------------------------------------------
DROP PROCEDURE IF EXISTS place_order;
DELIMITER $$
CREATE PROCEDURE place_order(
  IN p_customer_id BIGINT,
  IN p_restaurant_id BIGINT,
  IN p_delivery_address VARCHAR(1000),
  IN p_items_json JSON
)
BEGIN
  DECLARE v_order_id BIGINT DEFAULT NULL;
  DECLARE v_total DECIMAL(12,2) DEFAULT 0.00;
  DECLARE v_cnt INT DEFAULT 0;

  -- Validate items_json is array and not empty
  IF JSON_TYPE(p_items_json) != 'ARRAY' OR JSON_LENGTH(p_items_json) = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'items_json must be a non-empty JSON array';
  END IF;

  START TRANSACTION;

  -- Insert order header (total will be updated after calculating items)
  INSERT INTO orders (customer_id, restaurant_id, delivery_address, total_amount)
  VALUES (p_customer_id, p_restaurant_id, p_delivery_address, 0.00);

  SET v_order_id = LAST_INSERT_ID();

  -- Expand JSON array using JSON_TABLE (MySQL 8+)
  INSERT INTO order_items (order_id, menu_item_id, qty, unit_price)
  SELECT
    v_order_id AS order_id,
    ji.menu_item_id,
    ji.qty,
    mi.price
  FROM JSON_TABLE(p_items_json,
        "$[*]" COLUMNS (
          menu_item_id BIGINT PATH "$.menu_item_id",
          qty INT PATH "$.qty"
        )
      ) AS ji
  JOIN menu_items mi ON mi.id = ji.menu_item_id
  WHERE mi.restaurant_id = p_restaurant_id
    AND mi.available = 1;

  -- Ensure we actually inserted some order_items
  SELECT COUNT(*) INTO v_cnt FROM order_items WHERE order_id = v_order_id;
  IF v_cnt = 0 THEN
    ROLLBACK;
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'No valid/available menu items for this restaurant were provided';
  END IF;

  -- Compute total (sum of unit_price * qty from order_items)
  SELECT COALESCE(SUM(unit_price * qty),0) INTO v_total FROM order_items WHERE order_id = v_order_id;

  -- Update order total
  UPDATE orders SET total_amount = v_total WHERE id = v_order_id;

  COMMIT;

  -- Return the created order id
  SELECT v_order_id AS order_id, v_total AS total_amount;
END $$
DELIMITER ;

-- ----------------------------------------------------------------
-- 5) Stored procedure: update_order_status
-- ----------------------------------------------------------------
DROP PROCEDURE IF EXISTS update_order_status;
DELIMITER $$
CREATE PROCEDURE update_order_status(
  IN p_order_id BIGINT,
  IN p_new_status VARCHAR(50)
)
BEGIN
  -- Validate allowed statuses
  IF p_new_status NOT IN ('Pending','Preparing','Out for Delivery','Delivered','Cancelled') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid status value';
  END IF;

  UPDATE orders
  SET status = p_new_status, updated_at = CURRENT_TIMESTAMP
  WHERE id = p_order_id;

  SELECT id AS order_id, status, total_amount, updated_at FROM orders WHERE id = p_order_id;
END $$
DELIMITER ;

-- ----------------------------------------------------------------
-- 6) Stored procedure: get_order_details
--    Returns header + items (two result sets)
-- ----------------------------------------------------------------
DROP PROCEDURE IF EXISTS get_order_details;
DELIMITER $$
CREATE PROCEDURE get_order_details(
  IN p_order_id BIGINT
)
BEGIN
  -- Header
  SELECT o.id AS order_id,
         o.customer_id,
         u.name AS customer_name,
         o.restaurant_id,
         r.name AS restaurant_name,
         o.total_amount,
         o.status,
         o.delivery_address,
         o.placed_at,
         o.updated_at
  FROM orders o
  LEFT JOIN users u ON u.id = o.customer_id
  LEFT JOIN restaurants r ON r.id = o.restaurant_id
  WHERE o.id = p_order_id;

  -- Items
  SELECT oi.id AS order_item_id,
         oi.menu_item_id,
         mi.name AS menu_item_name,
         oi.qty,
         oi.unit_price,
         oi.line_total
  FROM order_items oi
  JOIN menu_items mi ON mi.id = oi.menu_item_id
  WHERE oi.order_id = p_order_id;
END $$
DELIMITER ;

-- ----------------------------------------------------------------
-- 7) Example usage & queries
-- ----------------------------------------------------------------

-- View restaurants
SELECT * FROM restaurants;

-- View menu for a restaurant (e.g., restaurant id = 1)
SELECT * FROM menu_items WHERE restaurant_id = 1 AND available = 1;

-- Place an order (example JSON items) as Alice (customer_id = 1) ordering from Bob's Burgers (restaurant_id = 1)
-- NOTE: run as a single statement/call in your client:
CALL place_order(1, 1, 'Flat 5, 101 Food Lane, Foodsville', '[{"menu_item_id":1,"qty":2},{"menu_item_id":2,"qty":1}]');

-- Suppose the call above returned order_id = 1. Track order:
CALL get_order_details(1);

-- Update order status (owner or admin action)
CALL update_order_status(1, 'Preparing');
CALL update_order_status(1, 'Out for Delivery');
CALL update_order_status(1, 'Delivered');

-- Customer: view order history
SELECT o.id, o.restaurant_id, r.name AS restaurant_name, o.total_amount, o.status, o.placed_at
FROM orders o
LEFT JOIN restaurants r ON r.id = o.restaurant_id
WHERE o.customer_id = 1
ORDER BY o.placed_at DESC;

-- Owner: view incoming orders for their restaurant
SELECT o.id, o.customer_id, u.name AS customer_name, o.total_amount, o.status, o.placed_at
FROM orders o
LEFT JOIN users u ON u.id = o.customer_id
WHERE o.restaurant_id = 1
ORDER BY o.placed_at DESC;

-- ----------------------------------------------------------------
-- 8) Clean-up / utility examples (optional)
-- ----------------------------------------------------------------
-- Example: mark a menu item unavailable
UPDATE menu_items SET available = 0 WHERE id = 3;

-- Delete a restaurant (will cascade menu items; orders will set restaurant_id to NULL because of ON DELETE SET NULL)
-- DELETE FROM restaurants WHERE id = 2;

-- End of script
