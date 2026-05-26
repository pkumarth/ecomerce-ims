
-- Combining Everything: The Current E-Commerce ERP Data Flow

-- database handles a complete inventory lifecycle:
--1 Procurement: You create a purchase_order.
--2 Transit: The vendor ships the goods, creating a tracking record in lots with a dynamic estimated_arrival timeline.
--3 Receiving & Quality Gate: The truck arrives. Clean goods go to lot_items, while broken stock hits rejected_items.
--4 Automation: A TRIGGER runs, auto-updating your global inventory_stock levels so the items immediately go live on your storefront.
--5 Audit: 3-Way Matching checks the supplier_invoice against your physical data before releasing cash.

---- IMS Managment---------
-- 1. Master Tables
CREATE TABLE products (
    product_id INT PRIMARY KEY AUTO_INCREMENT,
    sku VARCHAR(50) UNIQUE NOT NULL, -- Stock Keeping Unit
    name VARCHAR(255) NOT NULL,
    purchase_price DECIMAL(10,2) NOT NULL, -- Cost price for ERP
    retail_price DECIMAL(10,2) NOT NULL, -- Selling price
    supplier_id INT FOREIGN KEY REFERENCES suppliers(supplier_id)
);

CREATE TABLE suppliers (
    supplier_id INT PRIMARY KEY AUTO_INCREMENT,
    company_name VARCHAR(100) NOT NULL,
    contact_email VARCHAR(100),
    lead_time_days INT DEFAULT 7
);


CREATE TABLE warehouses (
    warehouse_id INT PRIMARY KEY AUTO_INCREMENT,
    name VARCHAR(100) NOT NULL,
    location VARCHAR(255) NOT NULL
);
-- Supplier Order Mangement i.e link supplier order with lots and inventory_stock-----
-- 1. The Master Purchase Order (Header)
CREATE TABLE purchase_orders (
    po_id INT PRIMARY KEY AUTO_INCREMENT,
    po_number VARCHAR(100) UNIQUE NOT NULL, -- e.g., PO-2026-0001
    supplier_id INT FOREIGN KEY REFERENCES suppliers(supplier_id),
    order_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    po_status ENUM('pending', 'partially_received', 'completed', 'cancelled','partially_returned','returned') DEFAULT 'pending'
);
-- 2. The Line Items requested in the PO(by default keep one sku for each po_item_id)
CREATE TABLE purchase_order_items (
    po_item_id INT PRIMARY KEY AUTO_INCREMENT,
    po_id INT FOREIGN KEY REFERENCES purchase_orders(po_id) ON DELETE CASCADE,
    product_id INT FOREIGN KEY REFERENCES products(product_id),
    quantity_ordered INT NOT NULL,
    unit_cost DECIMAL(10,2) NOT NULL,
    po_status ENUM('pending', 'completed', 'cancelled','returned') DEFAULT 'pending'
);
-- Tracking Supplier Rejections at the Loading Dock
-- 1. Standard lookups for common rejection causes
CREATE TABLE rejection_reasons (
    reason_id INT PRIMARY KEY AUTO_INCREMENT,
    reason_text VARCHAR(100) NOT NULL -- e.g., 'Broken/Damaged', 'Expired', 'Wrong SKU'
);
-- Auto-Updating PO Status (Trigger Strategy)
DELIMITER $$

CREATE TRIGGER after_lot_item_delivery
AFTER INSERT ON lot_items
FOR EACH ROW
BEGIN
    DECLARE v_po_id INT;
    DECLARE v_total_ordered INT DEFAULT 0;
    DECLARE v_total_received INT DEFAULT 0;

    -- 1. Identify which PO this delivery belongs to
    SELECT po_id INTO v_po_id 
    FROM purchase_order_items 
    WHERE po_item_id = NEW.po_item_id;

    -- 2. Calculate sum of all ordered items for this PO
    SELECT IFNULL(SUM(quantity_ordered), 0) INTO v_total_ordered
    FROM purchase_order_items
    WHERE po_id = v_po_id;

    -- 3. Calculate sum of all delivered items across ALL lots for this PO
    SELECT IFNULL(SUM(li.quantity_received), 0) INTO v_total_received
    FROM lot_items li
    JOIN purchase_order_items poi ON li.po_item_id = poi.po_item_id
    WHERE poi.po_id = v_po_id;

    -- 4. Evaluate and update the master PO Status
    IF v_total_received >= v_total_ordered THEN
        UPDATE purchase_orders 
        SET po_status = 'completed' 
        WHERE po_id = v_po_id;
    ELSEIF v_total_received > 0 THEN
        UPDATE purchase_orders 
        SET po_status = 'partially_received' 
        WHERE po_id = v_po_id;
    END IF;

END$$

DELIMITER ;

-- Complete Master Query: Ordered vs. Delivered vs. Rejected
SELECT 
    po.po_number,
    po.po_status AS current_po_status,
    p.sku,
    poi.quantity_ordered AS ordered,
    IFNULL(SUM(li.quantity_received), 0) AS accepted_in_inventory,
    IFNULL(SUM(ri.quantity_rejected), 0) AS rejected_at_dock,
    (poi.quantity_ordered - IFNULL(SUM(li.quantity_received), 0)) AS remaining_to_be_delivered
FROM purchase_orders po
JOIN purchase_order_items poi ON po.po_id = poi.po_id
JOIN products p ON poi.product_id = p.product_id
LEFT JOIN lot_items li ON poi.po_item_id = li.po_item_id
LEFT JOIN lots l ON li.lot_id = l.lot_id
LEFT JOIN rejected_items ri ON l.lot_id = ri.lot_id AND p.product_id = ri.product_id
WHERE po.po_number = 'PO-101'
GROUP BY poi.po_item_id, po.po_number, po.po_status, p.sku, poi.quantity_ordered;


-- 2. Logs physical items turned away at the dock
CREATE TABLE rejected_items (
    rejection_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_id INT FOREIGN KEY REFERENCES lots(lot_id) ON DELETE CASCADE,
    product_id INT FOREIGN KEY REFERENCES products(product_id),
    quantity_rejected INT NOT NULL,
    reason_id INT FOREIGN KEY REFERENCES rejection_reasons(reason_id),
    action_taken ENUM('returned_to_driver', 'destroyed_on_site', 'held_for_review') NOT NULL,
    logged_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- 3. The Master Lot Container (Represents one physical delivery vehicle/consignment container from the supplier)
CREATE TABLE lots (
    lot_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_number VARCHAR(100) UNIQUE NOT NULL, -- e.g., LOT-XYZ-01
    po_id INT FOREIGN KEY REFERENCES purchase_orders(po_id), -- Links Delivery to the PO
    received_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    delivery_note_ref VARCHAR(100)            -- Supplier's invoice or bill of lading
);
-- 4. Represents the individual product lines inside that specific lot (Linked to PO Line Items , by default keep one sku for each po_item_id )
CREATE TABLE lot_items (
    lot_item_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_id INT FOREIGN KEY REFERENCES lots(lot_id) ON DELETE CASCADE,
    po_item_id INT FOREIGN KEY REFERENCES purchase_order_items(po_item_id), -- Links SKU Delivery to PO SKU Request
    product_id INT FOREIGN KEY REFERENCES products(product_id),
    quantity_received INT NOT NULL,            -- Total original quantity delivered
    manufacture_date DATE,
    expiry_date DATE,                          -- Can be different for each product type
     cost_per_unit DECIMAL(10,2) NOT NULL      -- Landed cost for this specific batch
);
-- 5. Tracks exactly where each product from that lot-items is stored in the warehouse
CREATE TABLE inventory_lot_stock (
    lot_stock_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_item_id INT UNIQUE FOREIGN KEY REFERENCES lot_items(lot_item_id),
    warehouse_id INT FOREIGN KEY REFERENCES warehouses(warehouse_id),
    quantity_on_hand INT NOT NULL,            -- Remaining quantity to sell
    bin_location VARCHAR(50)                  -- Specific aisle/shelf location
);
-- 6. The Connected Lot Stock Table (Linked directly to Master Stock via Composite Key). Here all customer order , purchase order and inventory location is mapped
CREATE TABLE inventory_lot_stock_txns (
    transaction_id INT PRIMARY KEY AUTO_INCREMENT,
     -- Foreign Key references to both Master Inventory and Lot Items
    lot_item_id INT FOREIGN KEY REFERENCES lot_items(lot_item_id),
    bin_location VARCHAR(50),
    quantity_on_hand INT NOT NULL, 
    product_id INT NOT NULL,
    warehouse_id INT NOT NULL,
    transaction_type ENUM('customer_return', 'damaged_scrap', 'supplier_return', 'sale') NOT NULL,
    quantity INT NOT NULL, -- Positive for returns adding stock, negative for damages/sales removing stock
    notes TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
     -- This constraint creates the relational connection you requested
    FOREIGN KEY (product_id, warehouse_id) REFERENCES inventory_stock(product_id, warehouse_id)
);

-- 7. Master Global Stock Summary Table (Must have a composite UNIQUE constraint) . Tracks overall product in inventory , link this to lots
CREATE TABLE inventory_stock (
    product_id INT NOT NULL,
    warehouse_id INT NOT NULL,
    quantity_on_hand INT NOT NULL DEFAULT 0,
    quantity_reserved INT NOT NULL DEFAULT 0,
    reorder_level INT DEFAULT 10,
    PRIMARY KEY (product_id, warehouse_id), -- Composite Primary Key
    FOREIGN KEY (product_id) REFERENCES products(product_id),
    FOREIGN KEY (warehouse_id) REFERENCES warehouses(warehouse_id)
);

-- Trigger A: Automatic Increase (When New Lot Stock Arrives)
DELIMITER $$

CREATE TRIGGER after_lot_stock_insert
AFTER INSERT ON inventory_lot_stock_txns
FOR EACH ROW
BEGIN
    -- 1. Ensure master placeholder row exists
    INSERT IGNORE INTO inventory_stock (product_id, warehouse_id, quantity_on_hand, quantity_reserved)
    VALUES (NEW.product_id, NEW.warehouse_id, 0, 0);

    -- 2. Increment master total stock
    UPDATE inventory_stock 
    SET quantity_on_hand = quantity_on_hand + NEW.quantity_on_hand
    WHERE product_id = NEW.product_id AND warehouse_id = NEW.warehouse_id;
END$$

DELIMITER ;

-- Trigger B: Automatic Adjustment (For Returns, Sales, or Damages)
DELIMITER $$

CREATE TRIGGER after_lot_stock_update
AFTER UPDATE ON inventory_lot_stock_txns
FOR EACH ROW
BEGIN
    -- Calculate the exact difference between old lot stock and new lot stock
    DECLARE stock_difference INT;
    SET stock_difference = NEW.quantity_on_hand - OLD.quantity_on_hand;

    -- Apply that difference directly to the master summary
    UPDATE inventory_stock
    SET quantity_on_hand = quantity_on_hand + stock_difference
    WHERE product_id = NEW.product_id AND warehouse_id = NEW.warehouse_id;
END$$

DELIMITER ;
-- C. Verification Scenario  . Scrap 5 damaged items from a specific lot line item
UPDATE inventory_lot_stock 
SET quantity_on_hand = quantity_on_hand - 5 
WHERE lot_item_id = 12;


---------------------------------------------------------------------------------------
--Practical Workflow: Partial Deliveries Step-by-Step
--Step A: You order 1,000 T-Shirts and 500 Jeans from a supplier
-- 1. Create the Purchase Order, some more field need to be added
INSERT INTO purchase_orders (po_number, supplier_id) VALUES ('PO-101', 5); -- Generates po_id = 1

-- 2. Add requested items - create 10 item : create one item for each sku i.e. one qty, one entry  
INSERT INTO purchase_order_items (po_id, product_id, quantity_ordered, unit_cost) 
VALUES (1, 501, 1000, 10.00); -- T-Shirts (Generates po_item_id = 10)

INSERT INTO purchase_order_items (po_id, product_id, quantity_ordered, unit_cost) 
VALUES (1, 502, 500, 20.00);  -- Jeans (Generates po_item_id = 11)

--Step B: Supplier delivers Lot 1 (First Batch: 400 T-Shirts, 200 Jeans)
-- 1. Create the first delivery lot
INSERT INTO lots (lot_number, po_id, delivery_note_ref) VALUES ('LOT-01-PARTIAL', 1, 'DN-991'); -- lot_id = 20

-- 2. Log the SKU counts delivered against the PO lines
INSERT INTO lot_items (lot_id, po_item_id, product_id, quantity_received) 
VALUES (20, 10, 501, 400); -- 400 T-Shirts against PO line 10

INSERT INTO lot_items (lot_id, po_item_id, product_id, quantity_received) 
VALUES (20, 11, 502, 200); -- 200 Jeans against PO line 11
-- Step C: Supplier delivers Lot 2 (Second Batch: 600 T-Shirts, 300 Jeans)
-- 1. Create the second delivery lot
INSERT INTO lots (lot_number, po_id, delivery_note_ref) VALUES ('LOT-02-FINAL', 1, 'DN-995'); -- lot_id = 21

-- 2. Log the remaining items
INSERT INTO lot_items (lot_id, po_item_id, product_id, quantity_received) 
VALUES (21, 10, 501, 600); -- Remaining 600 T-Shirts

INSERT INTO lot_items (lot_id, po_item_id, product_id, quantity_received) 
VALUES (21, 11, 502, 300); -- Remaining 300 Jeans

-- The Tracking Query: Ordered vs. Delivered Balance SheetTo know exactly how much has been delivered across various lots and what is still pending for a specific Purchase Order, 
-- use this aggregation query:
SELECT 
    po.po_number,
    p.sku,
    p.name AS product_name,
    poi.quantity_ordered,
    IFNULL(SUM(li.quantity_received), 0) AS total_quantity_delivered,
    (poi.quantity_ordered - IFNULL(SUM(li.quantity_received), 0)) AS remaining_balance,
    GROUP_CONCAT(CONCAT(l.lot_number, ' (', li.quantity_received, ')') SEPARATOR ', ') AS delivery_lots_breakdown
FROM purchase_orders po
JOIN purchase_order_items poi ON po.po_id = poi.po_id
JOIN products p ON poi.product_id = p.product_id
LEFT JOIN lot_items li ON poi.po_item_id = li.po_item_id
LEFT JOIN lots l ON li.lot_id = l.lot_id
WHERE po.po_number = 'PO-101'
GROUP BY poi.po_item_id, po.po_number, p.sku, p.name, poi.quantity_ordered;


-- Supplier Invoicing (3-Way Matching) Module3-Way Matching is a vital internal control process in an ERP. It compares three documents before authorizing payment to a supplier:Purchase Order (PO): What did we ask for, and at what negotiated price?Lot Items (Receipt/GRN): What did we actually accept into our warehouse?Supplier Invoice: What is the vendor charging us for?If the quantities or prices do not match within an acceptable tolerance, the system flags the invoice for manual review

-- 1. Stores invoice documents received from suppliers
CREATE TABLE supplier_invoices (
    invoice_id INT PRIMARY KEY AUTO_INCREMENT,
    invoice_number VARCHAR(100) UNIQUE NOT NULL, -- Vendor's invoice ID
    po_id INT FOREIGN KEY REFERENCES purchase_orders(po_id),
    invoice_date DATE NOT NULL,
    total_amount_billed DECIMAL(10,2) NOT NULL,
    match_status ENUM('pending', 'matched', 'flagged_discrepancy', 'approved_for_payment') DEFAULT 'pending',
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

-- 2. Line items on the supplier's invoice
CREATE TABLE supplier_invoice_items (
    invoice_item_id INT PRIMARY KEY AUTO_INCREMENT,
    invoice_id INT FOREIGN KEY REFERENCES supplier_invoices(invoice_id) ON DELETE CASCADE,
    product_id INT FOREIGN KEY REFERENCES products(product_id),
    quantity_billed INT NOT NULL,
    unit_price_billed DECIMAL(10,2) NOT NULL
);
-- 3. The 3-Way Match Verification QueryWhen a vendor invoice arrives, your backend executes this query. It compares Ordered vs. Accepted vs. Billed quantities and prices
SELECT 
    p.sku,
    p.name AS product_name,
    
    -- 1. PO Data
    poi.quantity_ordered,
    poi.unit_cost AS negotiated_price,
    
    -- 2. Warehouse Receipt Data (Excludes Rejections)
    IFNULL(SUM(DISTINCT li.quantity_received), 0) AS quantity_accepted,
    
    -- 3. Supplier Invoice Data
    sii.quantity_billed,
    sii.unit_price_billed,
    
    -- Verification Flags
    CASE 
        WHEN sii.quantity_billed > IFNULL(SUM(DISTINCT li.quantity_received), 0) THEN 'FLAG: Overbilled Quantity'
        WHEN sii.unit_price_billed > poi.unit_cost THEN 'FLAG: Price Exceeds PO'
        ELSE 'OK'
    END AS match_verification
FROM supplier_invoices si
JOIN purchase_orders po ON si.po_id = po.po_id
JOIN purchase_order_items poi ON po.po_id = poi.po_id
JOIN products p ON poi.product_id = p.product_id
JOIN supplier_invoice_items sii ON si.invoice_id = sii.invoice_id AND p.product_id = sii.product_id
LEFT JOIN lot_items li ON poi.po_item_id = li.po_item_id
WHERE si.invoice_number = 'INV-VENDOR-991A'
GROUP BY p.sku, p.name, poi.quantity_ordered, poi.unit_cost, sii.quantity_billed, sii.unit_price_billed;

-- 3A. The Automation Trigger (Continuous Health Check)
DELIMITER $$

CREATE TRIGGER check_inventory_thresholds
AFTER UPDATE ON inventory_stock
FOR EACH ROW
BEGIN
    -- Check if stock dropped below reorder level
    IF NEW.quantity_on_hand <= NEW.reorder_level THEN
        -- Prevent duplicate active alerts for the same item/warehouse
        IF NOT EXISTS (
            SELECT 1 FROM inventory_alerts 
            WHERE product_id = NEW.product_id 
              AND warehouse_id = NEW.warehouse_id 
              AND alert_status = 'active'
        ) THEN
            INSERT INTO inventory_alerts (product_id, warehouse_id, current_stock, threshold_limit)
            VALUES (NEW.product_id, NEW.warehouse_id, NEW.quantity_on_hand, NEW.reorder_level);
        END IF;
        
    -- Auto-resolve alert if stock is replenished above reorder level
    ELSEIF NEW.quantity_on_hand > NEW.reorder_level THEN
        UPDATE inventory_alerts 
        SET alert_status = 'resolved', resolved_at = CURRENT_TIMESTAMP
        WHERE product_id = NEW.product_id 
          AND warehouse_id = NEW.warehouse_id 
          AND alert_status = 'active';
    END IF;
END$$

DELIMITER ;
--Procurement Dashboard Query: It pairs your low stock flags with the specific vendor responsible for the product
SELECT 
    w.name AS warehouse_name,
    p.sku,
    p.name AS product_name,
    s.company_name AS primary_supplier,
    ia.current_stock,
    ia.threshold_limit AS reorder_at,
    ia.triggered_at AS alert_raised_time
FROM inventory_alerts ia
JOIN products p ON ia.product_id = p.product_id
JOIN warehouses w ON ia.warehouse_id = w.warehouse_id
JOIN suppliers s ON p.supplier_id = s.supplier_id
WHERE ia.alert_status = 'active'
ORDER BY ia.triggered_at DESC;




build out the Customer Order Checkout Flow? We can design how the system selects lots using FIFO when an online order is placed.


---------------------------------------------------------------------------------------------------------------------------------------
----  E-Commerce ERP Data Flow.------
---------------------------------------------------------------------------------------------------------------------------------------

-- ====================================================================
-- 1. CORE & LOOKUP TABLES
-- ====================================================================
CREATE TABLE users (
    user_id INT PRIMARY KEY AUTO_INCREMENT,
    email VARCHAR(255) UNIQUE NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    role ENUM('customer', 'admin', 'warehouse_staff', 'finance') NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE suppliers (
    supplier_id INT PRIMARY KEY AUTO_INCREMENT,
    company_name VARCHAR(100) NOT NULL,
    contact_email VARCHAR(100),
    lead_time_days INT DEFAULT 7
);
--  EXTENDED PRODUCT VARIANT LAYER (PARENT-CHILD)
--a. Represents the master display page on the storefront (e.g., "Classic Cotton T-Shirt")
CREATE TABLE product_masters (
    master_id INT PRIMARY KEY AUTO_INCREMENT,
    title VARCHAR(255) NOT NULL,
    description TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

--b. Represents the actual physical SKU that a user buys, holding stock, sizes, and colors
CREATE TABLE products (
    product_id INT PRIMARY KEY AUTO_INCREMENT,
    master_id INT NOT NULL,
    sku VARCHAR(50) UNIQUE NOT NULL, -- e.g., TSHIRT-BLK-M
    size VARCHAR(20) NOT NULL,        -- e.g., 'S', 'M', 'L', 'XL'
    color VARCHAR(50) NOT NULL,       -- e.g., 'Black', 'Crimson Red'
    purchase_price DECIMAL(10,2) NOT NULL,
    retail_price DECIMAL(10,2) NOT NULL,
    supplier_id INT,
    FOREIGN KEY (master_id) REFERENCES product_masters(master_id) ON DELETE CASCADE
);

CREATE TABLE warehouses (
    warehouse_id INT PRIMARY KEY AUTO_INCREMENT,
    name VARCHAR(100) NOT NULL,
    location VARCHAR(255) NOT NULL
);

CREATE TABLE rejection_reasons (
    reason_id INT PRIMARY KEY AUTO_INCREMENT,
    reason_text VARCHAR(100) NOT NULL
);

-- CUSTOMER PRICING, COUPONS & WHOLESALE TIERS LAYER
--a.  Rules for automated bulk discounts (e.g., Buy 10+ get 15% off)
CREATE TABLE wholesale_pricing_tiers (
    tier_id INT PRIMARY KEY AUTO_INCREMENT,
    product_id INT NOT NULL,
    minimum_quantity INT NOT NULL, -- e.g., 10 units
    discount_percentage DECIMAL(5,2) NOT NULL, -- e.g., 15.00 for 15%
    FOREIGN KEY (product_id) REFERENCES products(product_id) ON DELETE CASCADE,
    UNIQUE(product_id, minimum_quantity)
);

--b. Storefront promotion coupons (e.g., WELCOME20)
CREATE TABLE discount_coupons (
    coupon_id INT PRIMARY KEY AUTO_INCREMENT,
    coupon_code VARCHAR(50) UNIQUE NOT NULL,
    discount_type ENUM('flat_amount', 'percentage') NOT NULL,
    discount_value DECIMAL(10,2) NOT NULL, -- Holds either flat dollar rate or percentage scalar
    min_order_value DECIMAL(10,2) DEFAULT 0.00,
    is_active BOOLEAN DEFAULT TRUE,
    expiry_date DATE NOT NULL
);

-- ====================================================================
-- 2. INVENTORY SUMMARY LAYER (CONNECTED LAYER)
-- ====================================================================
CREATE TABLE inventory_stock (
    product_id INT NOT NULL,
    warehouse_id INT NOT NULL,
    quantity_on_hand INT NOT NULL DEFAULT 0,
    quantity_reserved INT NOT NULL DEFAULT 0,
    reorder_level INT DEFAULT 10,
    PRIMARY KEY (product_id, warehouse_id),
    FOREIGN KEY (product_id) REFERENCES products(product_id),
    FOREIGN KEY (warehouse_id) REFERENCES warehouses(warehouse_id)
);

-- ====================================================================
-- 3. PROCUREMENT LAYER (PURCHASE ORDERS)
-- ====================================================================
CREATE TABLE purchase_orders (
    po_id INT PRIMARY KEY AUTO_INCREMENT,
    po_number VARCHAR(100) UNIQUE NOT NULL,
    supplier_id INT,
    order_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    po_status ENUM('pending', 'partially_received', 'completed', 'cancelled') DEFAULT 'pending',
    FOREIGN KEY (supplier_id) REFERENCES suppliers(supplier_id)
);

CREATE TABLE purchase_order_items (
    po_item_id INT PRIMARY KEY AUTO_INCREMENT,
    po_id INT,
    product_id INT,
    quantity_ordered INT NOT NULL,
    unit_cost DECIMAL(10,2) NOT NULL,
    FOREIGN KEY (po_id) REFERENCES purchase_orders(po_id) ON DELETE CASCADE,
    FOREIGN KEY (product_id) REFERENCES products(product_id)
);

-- ====================================================================
-- 4. TRACKING, LOTS & RECEIVING LAYER
-- ====================================================================
CREATE TABLE lots (
    lot_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_number VARCHAR(100) UNIQUE NOT NULL,
    po_id INT,
    delivery_note_ref VARCHAR(100),
    tracking_number VARCHAR(100) NULL,
    carrier_name VARCHAR(100) NULL,
    shipment_status ENUM('ordered', 'in_transit', 'customs_hold', 'out_for_delivery', 'delivered', 'delayed') DEFAULT 'ordered',
    estimated_arrival TIMESTAMP NULL,
    received_date TIMESTAMP NULL,
    FOREIGN KEY (po_id) REFERENCES purchase_orders(po_id)
);

CREATE TABLE lot_items (
    lot_item_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_id INT,
    po_item_id INT,
    product_id INT,
    quantity_received INT NOT NULL,
    manufacture_date DATE,
    expiry_date DATE,
    FOREIGN KEY (lot_id) REFERENCES lots(lot_id) ON DELETE CASCADE,
    FOREIGN KEY (po_item_id) REFERENCES purchase_order_items(po_item_id),
    FOREIGN KEY (product_id) REFERENCES products(product_id)
);

CREATE TABLE inventory_lot_stock (
    lot_stock_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_item_id INT UNIQUE,
    product_id INT NOT NULL,
    warehouse_id INT NOT NULL,
    quantity_on_hand INT NOT NULL,
    bin_location VARCHAR(50),
    FOREIGN KEY (lot_item_id) REFERENCES lot_items(lot_item_id),
    FOREIGN KEY (product_id, warehouse_id) REFERENCES inventory_stock(product_id, warehouse_id)
);

CREATE TABLE lot_transit_history (
    history_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_id INT,
    status_update ENUM('ordered', 'in_transit', 'customs_hold', 'out_for_delivery', 'delivered', 'delayed') NOT NULL,
    current_location VARCHAR(255) NULL,
    checkpoint_notes TEXT,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (lot_id) REFERENCES lots(lot_id) ON DELETE CASCADE
);

CREATE TABLE rejected_items (
    rejection_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_id INT,
    product_id INT,
    quantity_rejected INT NOT NULL,
    reason_id INT,
    action_taken ENUM('returned_to_driver', 'destroyed_on_site', 'held_for_review') NOT NULL,
    logged_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (lot_id) REFERENCES lots(lot_id) ON DELETE CASCADE,
    FOREIGN KEY (product_id) REFERENCES products(product_id),
    FOREIGN KEY (reason_id) REFERENCES rejection_reasons(reason_id)
);

CREATE TABLE inventory_transactions (
    transaction_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_item_id INT,
    warehouse_id INT,
    transaction_type ENUM('customer_return', 'damaged_scrap', 'supplier_return', 'sale') NOT NULL,
    quantity INT NOT NULL,
    notes TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (lot_item_id) REFERENCES lot_items(lot_item_id),
    FOREIGN KEY (warehouse_id) REFERENCES warehouses(warehouse_id)
);

-- ====================================================================
-- 5. FINANCE & ALERTS
-- ====================================================================
CREATE TABLE supplier_invoices (
    invoice_id INT PRIMARY KEY AUTO_INCREMENT,
    invoice_number VARCHAR(100) UNIQUE NOT NULL,
    po_id INT,
    invoice_date DATE NOT NULL,
    total_amount_billed DECIMAL(10,2) NOT NULL,
    match_status ENUM('pending', 'matched', 'flagged_discrepancy', 'approved_for_payment') DEFAULT 'pending',
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (po_id) REFERENCES purchase_orders(po_id)
);

CREATE TABLE supplier_invoice_items (
    invoice_item_id INT PRIMARY KEY AUTO_INCREMENT,
    invoice_id INT,
    product_id INT,
    quantity_billed INT NOT NULL,
    unit_price_billed DECIMAL(10,2) NOT NULL,
    FOREIGN KEY (invoice_id) REFERENCES supplier_invoices(invoice_id) ON DELETE CASCADE,
    FOREIGN KEY (product_id) REFERENCES products(product_id)
);

CREATE TABLE inventory_alerts (
    alert_id INT PRIMARY KEY AUTO_INCREMENT,
    product_id INT,
    warehouse_id INT,
    current_stock INT NOT NULL,
    threshold_limit INT NOT NULL,
    alert_status ENUM('active', 'acknowledged', 'resolved') DEFAULT 'active',
    triggered_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    resolved_at TIMESTAMP NULL,
    FOREIGN KEY (product_id, warehouse_id) REFERENCES inventory_stock(product_id, warehouse_id)
);

-- ====================================================================
-- AUTOMATION AUTOMATIC TRIGGERS
-- ====================================================================
DELIMITER $$

-- Trigger 1: Auto-Update PO Status when shipment line drops
CREATE TRIGGER after_lot_item_delivery
AFTER INSERT ON lot_items
FOR EACH ROW
BEGIN
    DECLARE v_po_id INT;
    DECLARE v_total_ordered INT DEFAULT 0;
    DECLARE v_total_received INT DEFAULT 0;

    SELECT po_id INTO v_po_id FROM purchase_order_items WHERE po_item_id = NEW.po_item_id;
    SELECT IFNULL(SUM(quantity_ordered), 0) INTO v_total_ordered FROM purchase_order_items WHERE po_id = v_po_id;
    
    SELECT IFNULL(SUM(li.quantity_received), 0) INTO v_total_received
    FROM lot_items li JOIN purchase_order_items poi ON li.po_item_id = poi.po_item_id
    WHERE poi.po_id = v_po_id;

    IF v_total_received >= v_total_ordered THEN
        UPDATE purchase_orders SET po_status = 'completed' WHERE po_id = v_po_id;
    ELSEIF v_total_received > 0 THEN
        UPDATE purchase_orders SET po_status = 'partially_received' WHERE po_id = v_po_id;
    END IF;
END$$

-- Trigger 2: Auto-Add New Lot items into Master Inventory summary
CREATE TRIGGER after_lot_stock_insert
AFTER INSERT ON inventory_lot_stock
FOR EACH ROW
BEGIN
    INSERT IGNORE INTO inventory_stock (product_id, warehouse_id, quantity_on_hand, quantity_reserved, reorder_level)
    VALUES (NEW.product_id, NEW.warehouse_id, 0, 0, 10);

    UPDATE inventory_stock 
    SET quantity_on_hand = quantity_on_hand + NEW.quantity_on_hand
    WHERE product_id = NEW.product_id AND warehouse_id = NEW.warehouse_id;
END$$

-- Trigger 3: Auto-Adjust Master Stock balance & manage active alerts
CREATE TRIGGER after_lot_stock_update
AFTER UPDATE ON inventory_lot_stock
FOR EACH ROW
BEGIN
    DECLARE stock_difference INT;
    SET stock_difference = NEW.quantity_on_hand - OLD.quantity_on_hand;

    UPDATE inventory_stock
    SET quantity_on_hand = quantity_on_hand + stock_difference
    WHERE product_id = NEW.product_id AND warehouse_id = NEW.warehouse_id;
END$$

-- Trigger 4: Health Check Monitoring for Alert Thresholds
CREATE TRIGGER check_inventory_thresholds
AFTER UPDATE ON inventory_stock
FOR EACH ROW
BEGIN
    IF NEW.quantity_on_hand <= NEW.reorder_level THEN
        IF NOT EXISTS (SELECT 1 FROM inventory_alerts WHERE product_id = NEW.product_id AND warehouse_id = NEW.warehouse_id AND alert_status = 'active') THEN
            INSERT INTO inventory_alerts (product_id, warehouse_id, current_stock, threshold_limit)
            VALUES (NEW.product_id, NEW.warehouse_id, NEW.quantity_on_hand, NEW.reorder_level);
        END IF;
    ELSEIF NEW.quantity_on_hand > NEW.reorder_level THEN
        UPDATE inventory_alerts SET alert_status = 'resolved', resolved_at = CURRENT_TIMESTAMP
        WHERE product_id = NEW.product_id AND warehouse_id = NEW.warehouse_id AND alert_status = 'active';
    END IF;
END$$

DELIMITER ;


--- Step 2: Runtime Transaction Lifecycle (Simulating the Flow)
---------------------------------------------------------------
-- 1. Initialize core settings
INSERT INTO warehouses (name, location) VALUES ('Central Delhi Hub', 'A-Block, Connaught Place, Delhi');
INSERT INTO suppliers (company_name, contact_email) VALUES ('Textile Corp Ltd', 'supply@textile.com');
INSERT INTO products (sku, name, purchase_price, retail_price, supplier_id) VALUES ('TSHIRT-BLK', 'Classic Black T-Shirt', 150.00, 499.00, 1);
INSERT INTO rejection_reasons (reason_text) VALUES ('Fabric Torn / Defective');

-- 2. Procurement creates a Purchase Order (PO-990) for 500 T-shirts
INSERT INTO purchase_orders (po_number, supplier_id) VALUES ('PO-990', 1);
INSERT INTO purchase_order_items (po_id, product_id, quantity_ordered, unit_cost) VALUES (1, 1, 500, 150.00);

-- 3. Supplier dispatches cargo: Track transit details and active ETA projections
UPDATE lots SET 
    tracking_number = 'FEDEX-TRANSIT-8812', 
    carrier_name = 'FedEx Freight', 
    shipment_status = 'in_transit',
    estimated_arrival = DATE_ADD(NOW(), INTERVAL 3 DAY)
WHERE lot_id = 1;

INSERT INTO lot_transit_history (lot_id, status_update, current_location, checkpoint_notes) 
VALUES (1, 'in_transit', 'Supplier Warehouse Loading Dock', 'Consignment picked up and packed.');

-- 4. Cargo arrives: 480 units are accepted into Lot 1, 20 are physically rejected at the gate
UPDATE lots SET shipment_status = 'delivered', received_date = NOW() WHERE lot_id = 1;

INSERT INTO lot_items (lot_id, po_item_id, product_id, quantity_received, manufacture_date) 
VALUES (1, 1, 1, 480, '2026-05-10');

INSERT INTO rejected_items (lot_id, product_id, quantity_rejected, reason_id, action_taken) 
VALUES (1, 1, 20, 1, 'returned_to_driver');

-- 5. Put-Away execution: Storing the 480 units on warehouse shelves (Triggers immediately fire here)
INSERT INTO inventory_lot_stock (lot_item_id, product_id, warehouse_id, quantity_on_hand, bin_location) 
VALUES (1, 1, 1, 480, 'Aisle-C4-Shelf-2');

-- 6. Floor Hazard Adjustment: 5 units suffer floor damage during stock placement
UPDATE inventory_lot_stock SET quantity_on_hand = quantity_on_hand - 5 WHERE lot_stock_id = 1;
INSERT INTO inventory_transactions (lot_item_id, warehouse_id, transaction_type, quantity, notes) 
VALUES (1, 1, 'damaged_scrap', -5, 'Boxes dropped during forklift movement.');

-- 7. Supplier Sends Invoice for Payment Verification
INSERT INTO supplier_invoices (invoice_number, po_id, invoice_date, total_amount_billed) VALUES ('INV-TEX-2026A', 1, '2026-05-25', 72000.00);
INSERT INTO supplier_invoice_items (invoice_id, product_id, quantity_billed, unit_price_billed) VALUES (1, 1, 480, 150.00);

 -- Step 3: Operational Control Queries
 --------------------------------------
 -- Query A: Inbound Logistics Dashboard (ETA & Tracker)
SELECT lot_number, carrier_name, tracking_number, shipment_status, estimated_arrival 
FROM lots 
WHERE shipment_status IN ('in_transit', 'delayed');

-- Query B: Reconciliation Summary (Ordered vs Received vs Rejected)
SELECT 
    po.po_number, po.po_status, p.sku, poi.quantity_ordered AS ordered,
    IFNULL(SUM(li.quantity_received), 0) AS accepted_in_inventory,
    IFNULL(SUM(ri.quantity_rejected), 0) AS rejected_at_dock
FROM purchase_orders po
JOIN purchase_order_items poi ON po.po_id = poi.po_id
JOIN products p ON poi.product_id = p.product_id
LEFT JOIN lot_items li ON poi.po_item_id = li.po_item_id
LEFT JOIN lots l ON li.lot_id = l.lot_id
LEFT JOIN rejected_items ri ON l.lot_id = ri.lot_id AND p.product_id = ri.product_id
GROUP BY po.po_id, p.sku;

-- Query C: Financial Audit View (3-Way Matching Desk)

SELECT 
    p.sku, poi.quantity_ordered, poi.unit_cost AS po_price,
    IFNULL(SUM(DISTINCT li.quantity_received), 0) AS quantity_accepted,
    sii.quantity_billed, sii.unit_price_billed,
    CASE 
        WHEN sii.quantity_billed > IFNULL(SUM(DISTINCT li.quantity_received), 0) THEN 'FLAG: Overbilled Quantity'
        WHEN sii.unit_price_billed > poi.unit_cost THEN 'FLAG: Price Exceeds PO'
        ELSE 'VERIFIED: OK TO PAY'
    END AS match_verification
FROM supplier_invoices si
JOIN purchase_order_items poi ON si.po_id = poi.po_id
JOIN products p ON poi.product_id = p.product_id
JOIN supplier_invoice_items sii ON si.invoice_id = sii.invoice_id AND p.product_id = sii.product_id
LEFT JOIN lot_items li ON poi.po_item_id = li.po_item_id
GROUP BY p.product_id, si.invoice_id;


-- Query D: Live Inventory & Critical Active Alert Panel
SELECT w.name AS warehouse, p.sku, i.quantity_on_hand, i.reorder_level,
       IF(i.quantity_on_hand <= i.reorder_level, '⚠️ LOW STOCK ALERT', '✅ HEALTHY') AS status
FROM inventory_stock i
JOIN products p ON i.product_id = p.product_id
JOIN warehouses w ON i.warehouse_id = w.warehouse_id;


--=============tables for Customer Orders and Order Items ===================================
-- ====================================================================
-- CUSTOMER OUTBOUND LAYER (ORDERS & SALES)
-- ====================================================================
-- Step 1: Outbound Relational Schema
CREATE TABLE orders (
    order_id INT PRIMARY KEY AUTO_INCREMENT,
    customer_id INT,
    order_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    order_status ENUM('pending_allocation', 'allocated', 'shipped', 'cancelled') DEFAULT 'pending_allocation',
    total_amount DECIMAL(10,2) NOT NULL,
    FOREIGN KEY (customer_id) REFERENCES users(user_id)
);

CREATE TABLE order_items (
    order_item_id INT PRIMARY KEY AUTO_INCREMENT,
    order_id INT,
    product_id INT,
    quantity_requested INT NOT NULL,
    quantity_allocated INT DEFAULT 0,
    unit_price DECIMAL(10,2) NOT NULL, -- Snapshot retail price at purchase
    FOREIGN KEY (order_id) REFERENCES orders(order_id) ON DELETE CASCADE,
    FOREIGN KEY (product_id) REFERENCES products(product_id)
);

-- Tracks exactly which lot(s) were used to fulfill each customer order item
CREATE TABLE order_item_allocations (
    allocation_id INT PRIMARY KEY AUTO_INCREMENT,
    order_item_id INT,
    lot_stock_id INT,
    quantity_taken INT NOT NULL,
    allocated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (order_item_id) REFERENCES order_items(order_item_id) ON DELETE CASCADE,
    FOREIGN KEY (lot_stock_id) REFERENCES inventory_lot_stock(lot_stock_id)
);

-- Step 2: Automated FIFO Allocation Engine
DELIMITER $$

CREATE PROCEDURE allocate_order_stock_fifo(IN p_order_id INT, IN p_warehouse_id INT)
PROCEDURE_MAIN: BEGIN
    -- Cursor variables to loop through ordered items
    DECLARE v_done INT DEFAULT FALSE;
    DECLARE v_order_item_id INT;
    DECLARE v_product_id INT;
    DECLARE v_qty_needed INT;
    
    -- Variables for the nested lot assignment loop
    DECLARE v_lot_done INT DEFAULT FALSE;
    DECLARE v_lot_stock_id INT;
    DECLARE v_lot_qty_available INT;
    DECLARE v_allocate_qty INT;
    
    -- Cursor to fetch all items requested in this specific customer order
    DECLARE item_cursor CURSOR FOR 
        SELECT order_item_id, product_id, quantity_requested 
        FROM order_items 
        WHERE order_id = p_order_id;
        
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;

    -- Start looping through each item in the customer order
    OPEN item_cursor;
    
    item_loop: LOOP
        FETCH item_cursor INTO v_order_item_id, v_product_id, v_qty_needed;
        IF v_done THEN
            LEAVE item_loop;
        END IF;
        
        -- Nested block to find and allocate stock from oldest lots first (FIFO)
        BEGIN
            -- Cursor to find active lots for this product in this warehouse, sorted by oldest lot first
            DECLARE lot_cursor CURSOR FOR
                SELECT ils.lot_stock_id, ils.quantity_on_hand
                FROM inventory_lot_stock ils
                JOIN lot_items li ON ils.lot_item_id = li.lot_item_id
                JOIN lots l ON li.lot_id = l.lot_id
                WHERE ils.product_id = v_product_id 
                  AND ils.warehouse_id = p_warehouse_id
                  AND ils.quantity_on_hand > 0
                ORDER BY l.received_date ASC, ils.lot_stock_id ASC; -- FIFO Sort Order
                
            DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_lot_done = TRUE;
            
            SET v_lot_done = FALSE;
            OPEN lot_cursor;
            
            lot_loop: LOOP
                FETCH lot_cursor INTO v_lot_stock_id, v_lot_qty_available;
                IF v_lot_done OR v_qty_needed <= 0 THEN
                    LEAVE lot_loop;
                END IF;
                
                -- Determine how much we can pull from this specific lot batch
                IF v_lot_qty_available >= v_qty_needed THEN
                    SET v_allocate_qty = v_qty_needed;
                ELSE
                    SET v_allocate_qty = v_lot_qty_available;
                END IF;
                
                -- 1. Log the exact batch allocation reference
                INSERT INTO order_item_allocations (order_item_id, lot_stock_id, quantity_taken)
                VALUES (v_order_item_id, v_lot_stock_id, v_allocate_qty);
                
                -- 2. Deduct physical stock from this specific lot batch
                -- (Note: This automatically triggers our previous 'after_lot_stock_update' trigger to drop master stock totals)
                UPDATE inventory_lot_stock 
                SET quantity_on_hand = quantity_on_hand - v_allocate_qty
                WHERE lot_stock_id = v_lot_stock_id;
                
                -- 3. Keep track of what is remaining to fulfill
                SET v_qty_needed = v_qty_needed - v_allocate_qty;
                
                -- Update the customer order item row with current fulfillment count
                UPDATE order_items 
                SET quantity_allocated = quantity_allocated + v_allocate_qty 
                WHERE order_item_id = v_order_item_id;
                
            END LOOP lot_loop;
            CLOSE lot_cursor;
        END;
        
    END LOOP item_loop;
    CLOSE item_cursor;
    
    -- Update the master order status once allocation processing completes
    UPDATE orders SET order_status = 'allocated' WHERE order_id = p_order_id;

END$$

DELIMITER ;

-- The Purchase Transaction: Customer buys 490 T-Shirts
-- 1. Customer creates a checkout order record
INSERT INTO orders (customer_id, total_amount) VALUES (2, 244510.00); -- order_id = 1

-- 2. Customer adds 490 Black T-Shirts to their cart
INSERT INTO order_items (order_id, product_id, quantity_requested, unit_price) 
VALUES (1, 1, 490, 499.00);

-- 3. RUN THE FIFO ENGINE (Processes Order ID 1 inside Warehouse ID 1)
CALL allocate_order_stock_fifo(1, 1);

-- Step 4: Verification and Audit Queries 
-- Query A: The FIFO Audit Trail (See Split Allocations)
SELECT 
    o.order_id,
    p.sku,
    oi.quantity_requested AS total_ordered,
    l.lot_number AS consumed_lot,
    oia.quantity_taken AS quantity_pulled_from_this_lot,
    ils.bin_location AS pick_aisle_location
FROM orders o
JOIN order_items oi ON o.order_id = oi.order_id
JOIN products p ON oi.product_id = p.product_id
JOIN order_item_allocations oia ON oi.order_item_id = oia.order_item_id
JOIN inventory_lot_stock ils ON oia.lot_stock_id = ils.lot_stock_id
JOIN lot_items li ON ils.lot_item_id = li.lot_item_id
JOIN lots l ON li.lot_id = l.lot_id
WHERE o.order_id = 1;

-- Query B: Warehouse Shelf Stock Balance After Checkout
SELECT l.lot_number, p.sku, ils.quantity_on_hand AS remaining_shelf_stock, ils.bin_location
FROM inventory_lot_stock ils
JOIN lot_items li ON ils.lot_item_id = li.lot_item_id
JOIN lots l ON li.lot_id = l.lot_id
JOIN products p ON ils.product_id = p.product_id;

-- ====================================================================
-- CUSTOMER RETURNS & RMA MODULE
-- ====================================================================

CREATE TABLE rma_requests (
    rma_id INT PRIMARY KEY AUTO_INCREMENT,
    order_id INT NOT NULL,
    customer_id INT NOT NULL,
    rma_number VARCHAR(100) UNIQUE NOT NULL, -- e.g., RMA-2026-0001
    status ENUM('authorized', 'received', 'inspected', 'completed', 'rejected') DEFAULT 'authorized',
    reason_category ENUM('size_fit', 'defective', 'changed_mind', 'wrong_item', 'damaged_transit') NOT NULL,
    customer_comments TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (order_id) REFERENCES orders(order_id),
    FOREIGN KEY (customer_id) REFERENCES users(user_id)
);

CREATE TABLE rma_items (
    rma_item_id INT PRIMARY KEY AUTO_INCREMENT,
    rma_id INT NOT NULL,
    order_item_id INT NOT NULL, -- Links back to the original order line item
    product_id INT NOT NULL,
    quantity_returned INT NOT NULL,
    FOREIGN KEY (rma_id) REFERENCES rma_requests(rma_id) ON DELETE CASCADE,
    FOREIGN KEY (order_item_id) REFERENCES order_items(order_item_id),
    FOREIGN KEY (product_id) REFERENCES products(product_id)
);

CREATE TABLE rma_inspections (
    inspection_id INT PRIMARY KEY AUTO_INCREMENT,
    rma_item_id INT NOT NULL,
    warehouse_id INT NOT NULL,
    inspected_qty INT NOT NULL,
    disposition ENUM('restock_to_lot', 'scrap_damaged', 'return_to_supplier') NOT NULL,
    inspection_notes TEXT,
    inspected_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (rma_item_id) REFERENCES rma_items(rma_item_id) ON DELETE CASCADE,
    FOREIGN KEY (warehouse_id) REFERENCES warehouses(warehouse_id)
);

-- ====================================================================
-- Multi-Warehouse Cross-Docking and Inter-Warehouse/Store Transfers
-- ====================================================================
-- ====================================================================
-- INTER-WAREHOUSE TRANSFERS & CROSS-DOCKING LAYER
-- ====================================================================
CREATE TABLE inventory_transfers (
    transfer_id INT PRIMARY KEY AUTO_INCREMENT,
    transfer_number VARCHAR(100) UNIQUE NOT NULL, -- e.g., TRSF-2026-0001
    source_warehouse_id INT NOT NULL,
    destination_warehouse_id INT NOT NULL,
    transfer_status ENUM('draft', 'requested', 'picked', 'in_transit', 'received', 'cancelled') DEFAULT 'requested',
    carrier_details VARCHAR(255),                  -- Truck number, driver info, or courier tag
    tracking_reference VARCHAR(100),
    is_cross_dock BOOLEAN DEFAULT FALSE,          -- Flaged TRUE if bypasses storage directly from receiving dock
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    shipped_at TIMESTAMP NULL,
    delivered_at TIMESTAMP NULL,
    FOREIGN KEY (source_warehouse_id) REFERENCES warehouses(warehouse_id),
    FOREIGN KEY (destination_warehouse_id) REFERENCES warehouses(warehouse_id)
);

CREATE TABLE inventory_transfer_items (
    transfer_item_id INT PRIMARY KEY AUTO_INCREMENT,
    transfer_id INT,
    product_id INT NOT NULL,
    lot_item_id INT NOT NULL,  -- CRUCIAL: Keeps the historical original supplier lot tied to the product!
    quantity_to_transfer INT NOT NULL,
    quantity_received INT DEFAULT 0,
    bin_location_source VARCHAR(50),
    bin_location_destination VARCHAR(50),
    FOREIGN KEY (transfer_id) REFERENCES inventory_transfers(transfer_id) ON DELETE CASCADE,
    FOREIGN KEY (product_id) REFERENCES products(product_id),
    FOREIGN KEY (lot_item_id) REFERENCES lot_items(lot_item_id)
);

-- Step 2: Stored Procedures for Safe Transfers
-- Procedure A: Dispatching the Transfer (Deduct from Source, Put In-Transit)
DELIMITER $$

CREATE PROCEDURE dispatch_warehouse_transfer(
    IN p_transfer_id INT,
    IN p_carrier_info VARCHAR(255),
    IN p_tracking_ref VARCHAR(100)
)
PROCEDURE_MAIN: BEGIN
    DECLARE v_done INT DEFAULT FALSE;
    DECLARE v_product_id INT;
    DECLARE v_lot_item_id INT;
    DECLARE v_qty_to_move INT;
    DECLARE v_source_wh INT;
    
    -- Cursor to iterate through items attached to this transfer request
    DECLARE transfer_items_cursor CURSOR FOR 
        SELECT product_id, lot_item_id, quantity_to_transfer 
        FROM inventory_transfer_items 
        WHERE transfer_id = p_transfer_id;
        
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;

    -- Fetch the source warehouse ID
    SELECT source_warehouse_id INTO v_source_wh FROM inventory_transfers WHERE transfer_id = p_transfer_id;

    OPEN transfer_items_cursor;
    dispatch_loop: LOOP
        FETCH transfer_items_cursor INTO v_product_id, v_lot_item_id, v_qty_to_move;
        IF v_done THEN
            LEAVE dispatch_loop;
        END IF;

        -- 1. Deduct stock from the specific lot sitting at the source warehouse
        UPDATE inventory_lot_stock 
        SET quantity_on_hand = quantity_on_hand - v_qty_to_move
        WHERE lot_item_id = v_lot_item_id AND warehouse_id = v_source_wh;

        -- 2. Log a standard audit ledger entry for the reduction
        INSERT INTO inventory_transactions (lot_item_id, warehouse_id, transaction_type, quantity, notes)
        VALUES (v_lot_item_id, v_source_wh, 'supplier_return', -v_qty_to_move, CONCAT('Dispatched out via transfer ID: ', p_transfer_id));

    END LOOP dispatch_loop;
    CLOSE transfer_items_cursor;

    -- Update parent header manifest status to live transit mode
    UPDATE inventory_transfers 
    SET transfer_status = 'in_transit', 
        carrier_details = p_carrier_info, 
        tracking_reference = p_tracking_ref,
        shipped_at = CURRENT_TIMESTAMP 
    WHERE transfer_id = p_transfer_id;

END$$

DELIMITER ;

-- Procedure B: Receiving the Transfer (Inject to Destination Warehouse)
DELIMITER $$

CREATE PROCEDURE receive_warehouse_transfer(
    IN p_transfer_id INT,
    IN p_bin_destination VARCHAR(50)
)
PROCEDURE_MAIN: BEGIN
    DECLARE v_done INT DEFAULT FALSE;
    DECLARE v_transfer_item_id INT;
    DECLARE v_product_id INT;
    DECLARE v_lot_item_id INT;
    DECLARE v_qty_received INT;
    DECLARE v_dest_wh INT;
    
    DECLARE receive_cursor CURSOR FOR 
        SELECT transfer_item_id, product_id, lot_item_id, quantity_to_transfer 
        FROM inventory_transfer_items 
        WHERE transfer_id = p_transfer_id;
        
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;

    SELECT destination_warehouse_id INTO v_dest_wh FROM inventory_transfers WHERE transfer_id = p_transfer_id;

    OPEN receive_cursor;
    receive_loop: LOOP
        FETCH receive_cursor INTO v_transfer_item_id, v_product_id, v_lot_item_id, v_qty_received;
        IF v_done THEN
            LEAVE receive_loop;
        END IF;

        -- 1. Insert or update the lot row inside the destination warehouse map
        -- (This fires our previous 'after_lot_stock_insert' trigger to populate master tracking balances automatically)
        INSERT INTO inventory_lot_stock (lot_item_id, product_id, warehouse_id, quantity_on_hand, bin_location)
        VALUES (v_lot_item_id, v_product_id, v_dest_wh, v_qty_received, p_bin_destination)
        ON DUPLICATE KEY UPDATE 
            quantity_on_hand = quantity_on_hand + v_qty_received;

        -- 2. Update line log tracking metrics
        UPDATE inventory_transfer_items 
        SET quantity_received = v_qty_received, bin_location_destination = p_bin_destination 
        WHERE transfer_item_id = v_transfer_item_id;

        -- 3. Log a standard audit ledger entry for the addition
        INSERT INTO inventory_transactions (lot_item_id, warehouse_id, transaction_type, quantity, notes)
        VALUES (v_lot_item_id, v_dest_wh, 'customer_return', v_qty_received, CONCAT('Received via transfer ID: ', p_transfer_id));

    END LOOP receive_loop;
    CLOSE receive_cursor;

    -- Finalize header documentation
    UPDATE inventory_transfers 
    SET transfer_status = 'received', delivered_at = CURRENT_TIMESTAMP 
    WHERE transfer_id = p_transfer_id;

END$$

DELIMITER ;

--  Step 3: Live Execution Walkthrough
-- 1. Setup a new storefront retail location (Warehouse ID 2)
INSERT INTO warehouses (name, location) VALUES ('V-Mart Connaught Place Store', 'Inner Circle, Sector 1, New Delhi');

-- 2. Draft an asset transfer request: Moving 50 units of TSHIRT-BLK from Central Hub (1) to retail store (2)
INSERT INTO inventory_transfers (transfer_number, source_warehouse_id, destination_warehouse_id)
VALUES ('TRSF-2026-9901', 1, 2); -- Generates transfer_id = 1

-- Match against product_id=1 and its original lot_item_id=2 (from our previous conversation history)
INSERT INTO inventory_transfer_items (transfer_id, product_id, lot_item_id, quantity_to_transfer, bin_location_source)
VALUES (1, 1, 2, 50, 'Aisle-D1-Shelf-1');

-- 3. EXECUTE DISPATCH: The truck drives out from Central Hub
CALL dispatch_warehouse_transfer(1, 'Logistics Tata 407 (DL-1LM-4412)', 'WAYBILL-88219');

-- 4. EXECUTE ARRIVAL RECEIVING: Truck pulls into store 2 dock, items are placed on floor display racks
CALL receive_warehouse_transfer(1, 'Display-Rack-Front-A');

-- Step 4: Real-Time Audit Reporting
--Query A: Global Inventory Snapshot (Tracking Across Locations)
SELECT 
    l.lot_number,
    p.sku,
    w.name AS warehouse_current_location,
    ils.quantity_on_hand AS localized_stock,
    ils.bin_location AS current_aisle_slot
FROM inventory_lot_stock ils
JOIN lot_items li ON ils.lot_item_id = li.lot_item_id
JOIN lots l ON li.lot_id = l.lot_id
JOIN products p ON ils.product_id = p.product_id
JOIN warehouses w ON ils.warehouse_id = w.warehouse_id
WHERE p.sku = 'TSHIRT-BLK';
--Query B: In-Transit Pipeline Monitor
SELECT 
    t.transfer_number,
    wh_src.name AS dispatched_from,
    wh_dst.name AS traveling_to,
    t.transfer_status,
    t.carrier_details,
    t.shipped_at
FROM inventory_transfers t
JOIN warehouses wh_src ON t.source_warehouse_id = wh_src.warehouse_id
JOIN warehouses wh_dst ON t.destination_warehouse_id = wh_dst.warehouse_id
WHERE t.transfer_status = 'in_transit';




-- ====================================================================
-- CYCLE COUNTING, AUDITING & INVENTORY WRITE-OFF LAYER
-- ====================================================================

CREATE TABLE stock_counts (
    count_id INT PRIMARY KEY AUTO_INCREMENT,
    count_reference VARCHAR(100) UNIQUE NOT NULL, -- e.g., AUDIT-2026-Q4
    warehouse_id INT NOT NULL,
    audit_status ENUM('draft', 'in_progress', 'submitted', 'approved_adjusted', 'rejected') DEFAULT 'draft',
    counted_by_user_id INT NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    completed_at TIMESTAMP NULL,
    FOREIGN KEY (warehouse_id) REFERENCES warehouses(warehouse_id),
    FOREIGN KEY (counted_by_user_id) REFERENCES users(user_id)
);

CREATE TABLE stock_count_items (
    count_item_id INT PRIMARY KEY AUTO_INCREMENT,
    count_id INT NOT NULL,
    lot_stock_id INT NOT NULL,     -- The exact warehouse lot row being audited
    system_qty INT NOT NULL,        -- What the database claims is on hand
    physical_qty_counted INT NOT NULL, -- What the human physically counted on the shelf
    variance INT GENERATED ALWAYS AS (physical_qty_counted - system_qty) STORED, -- Negative = missing stock, Positive = ghost stock found
    FOREIGN KEY (count_id) REFERENCES stock_counts(count_id) ON DELETE CASCADE,
    FOREIGN KEY (lot_stock_id) REFERENCES inventory_lot_stock(lot_stock_id)
);

CREATE TABLE inventory_write_offs (
    write_off_id INT PRIMARY KEY AUTO_INCREMENT,
    count_item_id INT NULL,         -- Links back to the cycle count that exposed the loss
    lot_stock_id INT NOT NULL,      -- The damaged/missing batch
    quantity_written_off INT NOT NULL,
    reason_code ENUM('theft_shrinkage', 'expired_spoilage', 'warehouse_damage', 'administrative_error') NOT NULL,
    financial_loss_value DECIMAL(10,2) NOT NULL, -- Calculated as quantity * product.purchase_price
    approved_by_user_id INT NOT NULL,
    approved_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (count_item_id) REFERENCES stock_count_items(count_item_id),
    FOREIGN KEY (lot_stock_id) REFERENCES inventory_lot_stock(lot_stock_id),
    FOREIGN KEY (approved_by_user_id) REFERENCES users(user_id)
);

-- Step 2: Automated Audit & Adjustment Engine
DELIMITER $$

CREATE PROCEDURE approve_and_adjust_cycle_count(
    IN p_count_id INT,
    IN p_approver_user_id INT
)
PROCEDURE_MAIN: BEGIN
    DECLARE v_done INT DEFAULT FALSE;
    DECLARE v_count_item_id INT;
    DECLARE v_lot_stock_id INT;
    DECLARE v_lot_item_id INT;
    DECLARE v_warehouse_id INT;
    DECLARE v_variance INT;
    DECLARE v_physical INT;
    DECLARE v_cost DECIMAL(10,2);
    
    -- Cursor to evaluate items inside this audit count sheet
    DECLARE audit_cursor CURSOR FOR 
        SELECT sci.count_item_id, sci.lot_stock_id, sci.variance, sci.physical_qty_counted, ils.lot_item_id, p.purchase_price, sc.warehouse_id
        FROM stock_count_items sci
        JOIN inventory_lot_stock ils ON sci.lot_stock_id = ils.lot_stock_id
        JOIN lot_items li ON ils.lot_item_id = li.lot_item_id
        JOIN products p ON li.product_id = p.product_id
        JOIN stock_counts sc ON sci.count_id = sc.count_id
        WHERE sci.count_id = p_count_id;
        
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = TRUE;

    -- Update parent audit header status
    UPDATE stock_counts 
    SET audit_status = 'approved_adjusted', completed_at = CURRENT_TIMESTAMP 
    WHERE count_id = p_count_id;

    OPEN audit_cursor;
    adjust_loop: LOOP
        FETCH audit_cursor INTO v_count_item_id, v_lot_stock_id, v_variance, v_physical, v_lot_item_id, v_cost, v_warehouse_id;
        IF v_done THEN
            LEAVE adjust_loop;
        END IF;

        -- If a mismatch variance is found, align the database with reality
        IF v_variance <> 0 THEN
            
            -- 1. Correct the active lot stock level to match the true physical count
            UPDATE inventory_lot_stock 
            SET quantity_on_hand = v_physical 
            WHERE lot_stock_id = v_lot_stock_id;

            -- 2. Create an audit trail transaction entry
            INSERT INTO inventory_transactions (lot_item_id, warehouse_id, transaction_type, quantity, notes)
            VALUES (v_lot_item_id, v_warehouse_id, 'damaged_scrap', v_variance, CONCAT('Adjusted via Cycle Count ID: ', p_count_id));

            -- 3. If it was a stock loss (negative variance), log it as an asset financial write-off
            IF v_variance < 0 THEN
                INSERT INTO inventory_write_offs (count_item_id, lot_stock_id, quantity_written_off, reason_code, financial_loss_value, approved_by_user_id)
                VALUES (
                    v_count_item_id, 
                    v_lot_stock_id, 
                    ABS(v_variance), 
                    'theft_shrinkage', 
                    (ABS(v_variance) * v_cost), 
                    p_approver_user_id
                );
            END IF;

        END IF;
    END LOOP adjust_loop;
    CLOSE audit_cursor;

END$$

DELIMITER ;
--==================================================================
-- Step 3: Simulating a Year-End Audit 
--==================================================================
-- 1. Create a cycle count request voucher
INSERT INTO stock_counts (count_reference, warehouse_id, counted_by_user_id)
VALUES ('COUNT-2026-YREND', 2, 1); -- Generates count_id = 1

-- 2. Log item lines: target lot_stock_id = 3 (The 50 units sitting in store 2)
-- Database states 50 units, Manager counts 47 units
INSERT INTO stock_count_items (count_id, lot_stock_id, system_qty, physical_qty_counted)
VALUES (1, 3, 50, 47);

-- 3. SUBMIT & RUN ADJUSTMENT ENGINE (Approver User ID 1 signs off on the data)
CALL approve_and_adjust_cycle_count(1, 1);

--==================================================================
--Step 4: Governance and Financial Integrity Reports
--==================================================================
-- Query A: The High-Level Shrinkage & Loss Statement
SELECT 
    w.name AS facility_name,
    p.sku,
    p.name AS item_name,
    iwo.quantity_written_off AS items_lost,
    iwo.reason_code,
    CONCAT('₹', FORMAT(iwo.financial_loss_value, 2)) AS direct_cost_hit,
    u.email AS authorized_by
FROM inventory_write_offs iwo
JOIN inventory_lot_stock ils ON iwo.lot_stock_id = ils.lot_stock_id
JOIN lot_items li ON ils.lot_item_id = li.lot_item_id
JOIN products p ON li.product_id = p.product_id
JOIN warehouses w ON ils.warehouse_id = w.warehouse_id
JOIN users u ON iwo.approved_by_user_id = u.user_id;

-- Query B: Warehouse Shelf Discrepancy Variances
SELECT sc.count_reference, p.sku, sci.system_qty, sci.physical_qty_counted, sci.variance
FROM stock_count_items sci
JOIN stock_counts sc ON sci.count_id = sc.count_id
JOIN inventory_lot_stock ils ON sci.lot_stock_id = ils.lot_stock_id
JOIN products p ON ils.product_id = p.product_id;

--Step 2: Live Price Calculation Function
-- 1. Insert a Master Product Listing
INSERT INTO product_masters (title, description) 
VALUES ('Premium Cotton Polo', 'Slim-fit breathable cotton blend polo shirt.'); -- master_id = 1

-- 2. Spin up separate SKU items for variants (Size/Color combinations)
INSERT INTO products (master_id, sku, size, color, purchase_price, retail_price)
VALUES (1, 'POLO-BLK-M', 'M', 'Black', 200.00, 599.00); -- product_id = 1 (Black, Size M)

INSERT INTO products (master_id, sku, size, color, purchase_price, retail_price)
VALUES (1, 'POLO-RED-L', 'L', 'Crimson Red', 200.00, 649.00); -- product_id = 2 (Red, Size L)

-- 3. Setup Wholesale Bulk Discount Tiers: Buy 20+ Black Polo shirts, get 10% off
INSERT INTO wholesale_pricing_tiers (product_id, minimum_quantity, discount_percentage)
VALUES (1, 20, 10.00);

-- 4. Setup a Promotional Coupon: "SUPER15" provides an extra 15% off orders over ₹2000
INSERT INTO discount_coupons (coupon_code, discount_type, discount_value, min_order_value, expiry_date)
VALUES ('SUPER15', 'percentage', 15.00, 2000.00, '2027-12-31');

--=====================================================
-- build out the Taxation Engine (GST/VAT brackets) based on regional shipping codes
--=====================================================
-- ====================================================================
-- REGIONAL TAXATION & GST/VAT BRACKET SYSTEM
-- ====================================================================

-- Master tax brackets based on product categories (e.g., Apparel = 12%, Electronics = 18%)
CREATE TABLE tax_categories (
    tax_category_id INT PRIMARY KEY AUTO_INCREMENT,
    category_name VARCHAR(100) NOT NULL, -- e.g., 'Apparel Standard', 'Electronics High'
    default_rate_percentage DECIMAL(5,2) NOT NULL -- Global fall-back rate
);

-- Regional shipping zones mapped by state/region codes
CREATE TABLE tax_zones (
    zone_id INT PRIMARY KEY AUTO_INCREMENT,
    state_code VARCHAR(10) NOT NULL,         -- e.g., 'DL' (Delhi), 'KA' (Karnataka), 'NY'
    country_code VARCHAR(3) NOT NULL,       -- e.g., 'IND', 'USA'
    zone_name VARCHAR(100) NOT NULL,
    UNIQUE(state_code, country_code)
);

-- Rules mapping how categories are taxed depending on warehouse origin vs. destination zone
CREATE TABLE tax_rates (
    tax_rate_id INT PRIMARY KEY AUTO_INCREMENT,
    tax_category_id INT NOT NULL,
    source_zone_id INT NOT NULL,      -- Origin warehouse location zone
    destination_zone_id INT NOT NULL, -- Customer shipping destination zone
    cgst_percentage DECIMAL(5,2) DEFAULT 0.00,  -- Central GST (Intra-state)
    sgst_percentage DECIMAL(5,2) DEFAULT 0.00,  -- State GST (Intra-state)
    igst_percentage DECIMAL(5,2) DEFAULT 0.00,  -- Integrated GST (Inter-state)
    vat_percentage DECIMAL(5,2) DEFAULT 0.00,   -- Standard VAT fallback rule
    FOREIGN KEY (tax_category_id) REFERENCES tax_categories(tax_category_id) ON DELETE CASCADE,
    FOREIGN KEY (source_zone_id) REFERENCES tax_zones(zone_id),
    FOREIGN KEY (destination_zone_id) REFERENCES tax_zones(zone_id)
);

-- Link products table to tax categories
ALTER TABLE products 
ADD COLUMN tax_category_id INT,
ADD FOREIGN KEY (tax_category_id) REFERENCES tax_categories(tax_category_id);

-- Operational Outbound Tables to store finalized calculated taxes
CREATE TABLE order_tax_details (
    order_tax_id INT PRIMARY KEY AUTO_INCREMENT,
    order_id INT NOT NULL,
    order_item_id INT NOT NULL,
    taxable_value DECIMAL(10,2) NOT NULL, -- Pre-tax net amount
    cgst_amount DECIMAL(10,2) DEFAULT 0.00,
    sgst_amount DECIMAL(10,2) DEFAULT 0.00,
    igst_amount DECIMAL(10,2) DEFAULT 0.00,
    vat_amount DECIMAL(10,2) DEFAULT 0.00,
    total_tax DECIMAL(10,2) NOT NULL,     -- Sum of all tax components
    FOREIGN KEY (order_id) REFERENCES orders(order_id) ON DELETE CASCADE,
    FOREIGN KEY (order_item_id) REFERENCES order_items(order_item_id) ON DELETE CASCADE
);
--Step 2: Automated Taxation Engine (Stored Procedure)
DELIMITER $$

CREATE PROCEDURE calculate_order_item_tax(
    IN p_order_id INT,
    IN p_order_item_id INT,
    IN p_warehouse_id INT,
    IN p_dest_state_code VARCHAR(10),
    IN p_dest_country_code VARCHAR(3)
)
PROCEDURE_MAIN: BEGIN
    DECLARE v_product_id INT;
    DECLARE v_qty INT;
    DECLARE v_unit_price DECIMAL(10,2);
    DECLARE v_tax_cat_id INT;
    
    DECLARE v_src_zone_id INT;
    DECLARE v_dest_zone_id INT;
    
    DECLARE v_cgst_rate DECIMAL(5,2) DEFAULT 0.00;
    DECLARE v_sgst_rate DECIMAL(5,2) DEFAULT 0.00;
    DECLARE v_igst_rate DECIMAL(5,2) DEFAULT 0.00;
    DECLARE v_vat_rate DECIMAL(5,2) DEFAULT 0.00;
    
    DECLARE v_taxable_value DECIMAL(10,2);
    DECLARE v_cgst_amt DECIMAL(10,2) DEFAULT 0.00;
    DECLARE v_sgst_amt DECIMAL(10,2) DEFAULT 0.00;
    DECLARE v_igst_amt DECIMAL(10,2) DEFAULT 0.00;
    DECLARE v_vat_amt DECIMAL(10,2) DEFAULT 0.00;
    DECLARE v_total_tax_amt DECIMAL(10,2) DEFAULT 0.00;

    -- 1. Extract Order Item metrics
    SELECT product_id, quantity_requested, unit_price 
    INTO v_product_id, v_qty, v_unit_price
    FROM order_items WHERE order_item_id = p_order_item_id;

    -- 2. Pull the product's tax categorization mapping
    SELECT tax_category_id INTO v_tax_cat_id FROM products WHERE product_id = v_product_id;
    SET v_taxable_value = v_qty * v_unit_price;

    -- 3. Resolve source warehouse state zone
    -- Split or parse address formats here if necessary; assumes warehouse points to a distinct zone
    SELECT CASE 
        WHEN warehouse_id = 1 THEN (SELECT zone_id FROM tax_zones WHERE state_code = 'DL' AND country_code = 'IND')
        WHEN warehouse_id = 2 THEN (SELECT zone_id FROM tax_zones WHERE state_code = 'KA' AND country_code = 'IND')
    END INTO v_src_zone_id;

    -- 4. Resolve destination customer state zone (Create dynamically if missing)
    INSERT IGNORE INTO tax_zones (state_code, country_code, zone_name) 
    VALUES (p_dest_state_code, p_dest_country_code, CONCAT('Zone ', p_dest_state_code));
    
    SELECT zone_id INTO v_dest_zone_id FROM tax_zones 
    WHERE state_code = p_dest_state_code AND country_code = p_dest_country_code;

    -- 5. Extract active structural tax rate configuration row
    SELECT IFNULL(cgst_percentage, 0.00), IFNULL(sgst_percentage, 0.00), IFNULL(igst_percentage, 0.00), IFNULL(vat_percentage, 0.00)
    INTO v_cgst_rate, v_sgst_rate, v_igst_rate, v_vat_rate
    FROM tax_rates
    WHERE tax_category_id = v_tax_cat_id 
      AND source_zone_id = v_src_zone_id 
      AND destination_zone_id = v_dest_zone_id
    LIMIT 1;

    -- Fallback safety check if a custom mapping row doesn't exist
    IF v_cgst_rate = 0 AND v_sgst_rate = 0 AND v_igst_rate = 0 AND v_vat_rate = 0 THEN
        SELECT default_rate_percentage INTO v_vat_rate FROM tax_categories WHERE tax_category_id = v_tax_cat_id;
    END IF;

    -- 6. Perform financial math rounding
    SET v_cgst_amt = ROUND((v_taxable_value * v_cgst_rate) / 100.00, 2);
    SET v_sgst_amt = ROUND((v_taxable_value * v_sgst_rate) / 100.00, 2);
    SET v_igst_amt = ROUND((v_taxable_value * v_igst_rate) / 100.00, 2);
    SET v_vat_amt  = ROUND((v_taxable_value * v_vat_rate) / 100.00, 2);
    SET v_total_tax_amt = v_cgst_amt + v_sgst_amt + v_igst_amt + v_vat_amt;

    -- 7. Commit calculation ledger row
    INSERT INTO order_tax_details (order_id, order_item_id, taxable_value, cgst_amount, sgst_amount, igst_amount, vat_amount, total_tax)
    VALUES (p_order_id, p_order_item_id, v_taxable_value, v_cgst_amt, v_sgst_amt, v_igst_amt, v_vat_amt, v_total_tax_amt);

END$$

DELIMITER ;

-- Step 3: Lifecycle Simulation (Intra-State vs. Inter-State Tax)
-- 1. Initialize Tax Zones (Delhi & Karnataka)
INSERT INTO tax_zones (state_code, country_code, zone_name) VALUES ('DL', 'IND', 'Delhi NCR Zone');
INSERT INTO tax_zones (state_code, country_code, zone_name) VALUES ('KA', 'IND', 'Karnataka South Zone');

-- 2. Define standard Apparel Tax Category (12% baseline GST)
INSERT INTO tax_categories (category_name, default_rate_percentage) VALUES ('Apparel Standard Rules', 12.00);
UPDATE products SET tax_category_id = 1 WHERE product_id = 1; -- Tie Black Polo variant to Category 1

-- 3. Map GST Matrices
-- Rule A: Delhi Warehouse to Delhi Customer -> Local Tax (6% CGST + 6% SGST)
INSERT INTO tax_rates (tax_category_id, source_zone_id, destination_zone_id, cgst_percentage, sgst_percentage)
VALUES (1, 1, 1, 6.00, 6.00);

-- Rule B: Delhi Warehouse to Karnataka Customer -> Integrated Tax (12% IGST)
INSERT INTO tax_rates (tax_category_id, source_zone_id, destination_zone_id, igst_percentage)
VALUES (1, 1, 2, 12.00);

-- 4. Setup mock checkout carts for separate customer regions
-- Cart 1: Customer shipping locally inside Delhi
INSERT INTO orders (customer_id, total_amount) VALUES (2, 599.00);
INSERT INTO order_items (order_id, product_id, quantity_requested, unit_price) VALUES (2, 1, 1, 599.00);
CALL calculate_order_item_tax(2, 2, 1, 'DL', 'IND');

-- Cart 2: Customer shipping interstate over to Bengaluru, Karnataka
INSERT INTO orders (customer_id, total_amount) VALUES (2, 599.00);
INSERT INTO order_items (order_id, product_id, quantity_requested, unit_price) VALUES (3, 1, 1, 599.00);
CALL calculate_order_item_tax(3, 3, 1, 'KA', 'IND');

--Step 4: Compliance Tax Reporting
SELECT 
    o.order_id,
    p.sku,
    tz_dst.zone_name AS destination_zone,
    otd.taxable_value AS net_sales_amount,
    otd.cgst_amount,
    otd.sgst_amount,
    otd.igst_amount,
    otd.total_tax,
    (otd.taxable_value + otd.total_tax) AS gross_invoice_billing
FROM order_tax_details otd
JOIN orders o ON otd.order_id = o.order_id
JOIN order_items oi ON otd.order_item_id = oi.order_item_id
JOIN products p ON oi.product_id = p.product_id
-- Parse target destination via tax records
JOIN tax_zones tz_dst ON tz_dst.zone_id = (
    SELECT zone_id FROM tax_zones 
    WHERE state_code = IF(otd.igst_amount > 0, 'KA', 'DL') AND country_code = 'IND' LIMIT 1
);



