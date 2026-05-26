-- 1. Core & Authentication

CREATE TABLE users (
    user_id INT PRIMARY KEY AUTO_INCREMENT,
    email VARCHAR(255) UNIQUE NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    role ENUM('customer', 'admin', 'warehouse_staff', 'finance') NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE profiles (
    profile_id INT PRIMARY KEY AUTO_INCREMENT,
    user_id INT UNIQUE FOREIGN KEY REFERENCES users(user_id),
    first_name VARCHAR(100),
    last_name VARCHAR(100),
    phone VARCHAR(20)
);

-- 2. Product Catalog & Inventory (ERP Core)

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

-- 1. Master Global Stock Summary Table (Must have a composite UNIQUE constraint) . Tracks overall product in inventory , link this to lots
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

-- 2. Represents the overall shipment/consignment container from the supplier
CREATE TABLE lots (
    lot_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_number VARCHAR(100) UNIQUE NOT NULL,   -- Master Lot/GRN Number (e.g., GRN-2026-001)
    supplier_id INT FOREIGN KEY REFERENCES suppliers(supplier_id),
    received_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    invoice_reference VARCHAR(100)            -- Supplier's invoice or bill of lading
);

-- 3.  Represents the individual product lines inside that specific lot . Also, Individual Line Items inside a Supplier Lot Container

CREATE TABLE lot_items (
    lot_item_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_id INT FOREIGN KEY REFERENCES lots(lot_id) ON DELETE CASCADE,
    product_id INT FOREIGN KEY REFERENCES products(product_id),
    manufacture_date DATE,
    expiry_date DATE,                         -- Can be different for each product type
    quantity_received INT NOT NULL,           -- Total original quantity delivered
    cost_per_unit DECIMAL(10,2) NOT NULL      -- Landed cost for this specific batch
);

-- 4. Tracks exactly where each product from that lot is stored in the warehouse
CREATE TABLE inventory_lot_stock (
    lot_stock_id INT PRIMARY KEY AUTO_INCREMENT,
    lot_item_id INT UNIQUE FOREIGN KEY REFERENCES lot_items(lot_item_id),
    warehouse_id INT FOREIGN KEY REFERENCES warehouses(warehouse_id),
    quantity_on_hand INT NOT NULL,            -- Remaining quantity to sell
    bin_location VARCHAR(50)                  -- Specific aisle/shelf location
);

-- 5. The Connected Lot Stock Table (Linked directly to Master Stock via Composite Key). Create the Inventory Transactions Table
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

-- 3. Order Management System (OMS)
CREATE TABLE orders (
    order_id INT PRIMARY KEY AUTO_INCREMENT,
    customer_id INT FOREIGN KEY REFERENCES users(user_id),
    order_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    order_status ENUM('pending', 'processing', 'shipped', 'delivered', 'cancelled') NOT NULL,
    total_amount DECIMAL(10,2) NOT NULL
);

CREATE TABLE order_items (
    order_item_id INT PRIMARY KEY AUTO_INCREMENT,
    order_id INT FOREIGN KEY REFERENCES orders(order_id) ON DELETE CASCADE,
    product_id INT FOREIGN KEY REFERENCES products(product_id),
    quantity INT NOT NULL,
    unit_price DECIMAL(10,2) NOT NULL
);

-- 4. Logistics & Fulfillment (WMS)
CREATE TABLE shipments (
    shipment_id INT PRIMARY KEY AUTO_INCREMENT,
    order_id INT UNIQUE FOREIGN KEY REFERENCES orders(order_id),
    warehouse_id INT FOREIGN KEY REFERENCES warehouses(warehouse_id),
    tracking_number VARCHAR(100),
    carrier VARCHAR(50), -- e.g., FedEx, DHL
    shipped_at TIMESTAMP,
    delivery_status ENUM('in_transit', 'out_for_delivery', 'delivered')
);

-- 5. Finance & Accounting
CREATE TABLE invoices (
    invoice_id INT PRIMARY KEY AUTO_INCREMENT,
    order_id INT UNIQUE FOREIGN KEY REFERENCES orders(order_id),
    invoice_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    tax_amount DECIMAL(10,2) NOT NULL,
    grand_total DECIMAL(10,2) NOT NULL,
    payment_status ENUM('unpaid', 'paid', 'refunded') NOT NULL
);

CREATE TABLE general_ledger (
    entry_id INT PRIMARY KEY AUTO_INCREMENT,
    invoice_id INT FOREIGN KEY REFERENCES invoices(invoice_id),
    account_type ENUM('revenue', 'asset', 'liability', 'expense') NOT NULL,
    debit DECIMAL(10,2) DEFAULT 0.00,
    credit DECIMAL(10,2) DEFAULT 0.00,
    entry_date TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);