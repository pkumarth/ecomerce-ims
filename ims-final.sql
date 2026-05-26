-- ====================================================================
-- E-COMMERCE CORE ERP CLEANUP SCRIPT (REVERSE DEPENDENCY DROP)
-- ====================================================================

-- Disable foreign key checks temporarily to guarantee a clean, unblocked wipe
SET FOREIGN_KEY_CHECKS = 0;

-- Drop Layer 8: Supplier Finances & Alerts
DROP TABLE IF EXISTS inventory_alerts;
DROP TABLE IF EXISTS supplier_invoice_items;
DROP TABLE IF EXISTS supplier_invoices;

-- Drop Layer 7: Reverse Logistics (Returns & Auditing)
DROP TABLE IF EXISTS inventory_write_offs;
DROP TABLE IF EXISTS stock_count_items;
DROP TABLE IF EXISTS stock_counts;
DROP TABLE IF EXISTS rma_inspections;
DROP TABLE IF EXISTS rma_items;
DROP TABLE IF EXISTS rma_requests;

-- Drop Layer 6: Customer Outbound (Sales & Fulfillment)
DROP TABLE IF EXISTS order_tax_details;
DROP TABLE IF EXISTS order_item_allocations;
DROP TABLE IF EXISTS order_items;
DROP TABLE IF EXISTS orders;

-- Drop Layer 5: Warehouse Management & Logistics
DROP TABLE IF EXISTS inventory_transfer_items;
DROP TABLE IF EXISTS inventory_transfers;
DROP TABLE IF EXISTS inventory_transactions;
DROP TABLE IF EXISTS rejected_items;
DROP TABLE IF EXISTS lot_transit_history;
DROP TABLE IF EXISTS inventory_lot_stock;

-- Drop Layer 4: Procurement & Inbound Inventory Tracking
DROP TABLE IF EXISTS lot_items;
DROP TABLE IF EXISTS lots;
DROP TABLE IF EXISTS purchase_order_items;
DROP TABLE IF EXISTS purchase_orders;

-- Drop Layer 3: Pricing Logic
DROP TABLE IF EXISTS tax_rates;
DROP TABLE IF EXISTS wholesale_pricing_tiers;

-- Drop Layer 2: Product Catalog & Core Inventory Summary
DROP TABLE IF EXISTS inventory_stock;
DROP TABLE IF EXISTS products;

-- Drop Layer 1: Master Data & Lookup Tables
DROP TABLE IF EXISTS discount_coupons;
DROP TABLE IF EXISTS tax_zones;
DROP TABLE IF EXISTS tax_categories;
DROP TABLE IF EXISTS product_masters;
DROP TABLE IF EXISTS rejection_reasons;
DROP TABLE IF EXISTS warehouses;
DROP TABLE IF EXISTS suppliers;
DROP TABLE IF EXISTS users;

-- Re-enable foreign key checks for production safety
SET FOREIGN_KEY_CHECKS = 1;


-- ====================================================================
-- E-COMMERCE CORE ERP DATABASE SCHEMA (COMPLETE CONSOLIDATION)
-- ====================================================================

-- ====================================================================
-- LAYER 1: MASTER DATA & LOOKUP TABLES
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

CREATE TABLE warehouses (
    warehouse_id INT PRIMARY KEY AUTO_INCREMENT,
    name VARCHAR(100) NOT NULL,
    location VARCHAR(255) NOT NULL
);

CREATE TABLE rejection_reasons (
    reason_id INT PRIMARY KEY AUTO_INCREMENT,
    reason_text VARCHAR(100) NOT NULL
);

CREATE TABLE product_masters (
    master_id INT PRIMARY KEY AUTO_INCREMENT,
    title VARCHAR(255) NOT NULL,
    description TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE tax_categories (
    tax_category_id INT PRIMARY KEY AUTO_INCREMENT,
    category_name VARCHAR(100) NOT NULL,
    default_rate_percentage DECIMAL(5,2) NOT NULL
);

CREATE TABLE tax_zones (
    zone_id INT PRIMARY KEY AUTO_INCREMENT,
    state_code VARCHAR(10) NOT NULL,
    country_code VARCHAR(3) NOT NULL,
    zone_name VARCHAR(100) NOT NULL,
    UNIQUE(state_code, country_code)
);

CREATE TABLE discount_coupons (
    coupon_id INT PRIMARY KEY AUTO_INCREMENT,
    coupon_code VARCHAR(50) UNIQUE NOT NULL,
    discount_type ENUM('flat_amount', 'percentage') NOT NULL,
    discount_value DECIMAL(10,2) NOT NULL,
    min_order_value DECIMAL(10,2) DEFAULT 0.00,
    is_active BOOLEAN DEFAULT TRUE,
    expiry_date DATE NOT NULL
);

-- ====================================================================
-- LAYER 2: PRODUCT CATALOG & CORE INVENTORY SUMMARY
-- ====================================================================

CREATE TABLE products (
    product_id INT PRIMARY KEY AUTO_INCREMENT,
    master_id INT NOT NULL,
    sku VARCHAR(50) UNIQUE NOT NULL,
    size VARCHAR(20) NOT NULL,
    color VARCHAR(50) NOT NULL,
    purchase_price DECIMAL(10,2) NOT NULL,
    retail_price DECIMAL(10,2) NOT NULL,
    supplier_id INT,
    tax_category_id INT,
    FOREIGN KEY (master_id) REFERENCES product_masters(master_id) ON DELETE CASCADE,
    FOREIGN KEY (supplier_id) REFERENCES suppliers(supplier_id),
    FOREIGN KEY (tax_category_id) REFERENCES tax_categories(tax_category_id)
);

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
-- LAYER 3: PRICING LOGIC
-- ====================================================================

CREATE TABLE wholesale_pricing_tiers (
    tier_id INT PRIMARY KEY AUTO_INCREMENT,
    product_id INT NOT NULL,
    minimum_quantity INT NOT NULL,
    discount_percentage DECIMAL(5,2) NOT NULL,
    FOREIGN KEY (product_id) REFERENCES products(product_id) ON DELETE CASCADE,
    UNIQUE(product_id, minimum_quantity)
);

CREATE TABLE tax_rates (
    tax_rate_id INT PRIMARY KEY AUTO_INCREMENT,
    tax_category_id INT NOT NULL,
    source_zone_id INT NOT NULL,
    destination_zone_id INT NOT NULL,
    cgst_percentage DECIMAL(5,2) DEFAULT 0.00,
    sgst_percentage DECIMAL(5,2) DEFAULT 0.00,
    igst_percentage DECIMAL(5,2) DEFAULT 0.00,
    vat_percentage DECIMAL(5,2) DEFAULT 0.00,
    FOREIGN KEY (tax_category_id) REFERENCES tax_categories(tax_category_id) ON DELETE CASCADE,
    FOREIGN KEY (source_zone_id) REFERENCES tax_zones(zone_id),
    FOREIGN KEY (destination_zone_id) REFERENCES tax_zones(zone_id)
);

-- ====================================================================
-- LAYER 4: PROCUREMENT & INBOUND INVENTORY TRACKING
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

-- ====================================================================
-- LAYER 5: WAREHOUSE MANAGEMENT & LOGISTICS
-- ====================================================================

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

CREATE TABLE inventory_transfers (
    transfer_id INT PRIMARY KEY AUTO_INCREMENT,
    transfer_number VARCHAR(100) UNIQUE NOT NULL,
    source_warehouse_id INT NOT NULL,
    destination_warehouse_id INT NOT NULL,
    transfer_status ENUM('draft', 'requested', 'picked', 'in_transit', 'received', 'cancelled') DEFAULT 'requested',
    carrier_details VARCHAR(255),
    tracking_reference VARCHAR(100),
    is_cross_dock BOOLEAN DEFAULT FALSE,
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
    lot_item_id INT NOT NULL,
    quantity_to_transfer INT NOT NULL,
    quantity_received INT DEFAULT 0,
    bin_location_source VARCHAR(50),
    bin_location_destination VARCHAR(50),
    FOREIGN KEY (transfer_id) REFERENCES inventory_transfers(transfer_id) ON DELETE CASCADE,
    FOREIGN KEY (product_id) REFERENCES products(product_id),
    FOREIGN KEY (lot_item_id) REFERENCES lot_items(lot_item_id)
);

-- ====================================================================
-- LAYER 6: CUSTOMER OUTBOUND (SALES & FULLFILLMENT)
-- ====================================================================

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
    unit_price DECIMAL(10,2) NOT NULL,
    FOREIGN KEY (order_id) REFERENCES orders(order_id) ON DELETE CASCADE,FOREIGN KEY (product_id) REFERENCES products(product_id)
    );

CREATE TABLE order_item_allocations (
    allocation_id INT PRIMARY KEY AUTO_INCREMENT,
    order_item_id INT,lot_stock_id INT,
    quantity_taken INT NOT NULL,
    allocated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (order_item_id) REFERENCES order_items(order_item_id) ON DELETE CASCADE,
    FOREIGN KEY (lot_stock_id) REFERENCES inventory_lot_stock(lot_stock_id));
CREATE TABLE order_tax_details (
    order_tax_id INT PRIMARY KEY AUTO_INCREMENT,
    order_id INT NOT NULL,
    order_item_id INT NOT NULL,
    taxable_value DECIMAL(10,2) NOT NULL,
    cgst_amount DECIMAL(10,2) DEFAULT 0.00,
    sgst_amount DECIMAL(10,2) DEFAULT 0.00,
    igst_amount DECIMAL(10,2) DEFAULT 0.00,
    vat_amount DECIMAL(10,2) DEFAULT 0.00,
    total_tax DECIMAL(10,2) NOT NULL,
    FOREIGN KEY (order_id) REFERENCES orders(order_id) ON DELETE CASCADE,
    FOREIGN KEY (order_item_id) REFERENCES order_items(order_item_id) ON DELETE CASCADE
    );-- ====================================================================
    -- LAYER 7: REVERSE LOGISTICS (RETURNS & AUDITING)
    -- ====================================================================
CREATE TABLE rma_requests (
    rma_id INT PRIMARY KEY AUTO_INCREMENT,
    order_id INT NOT NULL,
    customer_id INT NOT NULL,
    rma_number VARCHAR(100) UNIQUE NOT NULL,
    status ENUM('authorized', 'received', 'inspected', 'completed', 'rejected') DEFAULT 'authorized',
    reason_category ENUM('size_fit', 'defective', 'changed_mind', 'wrong_item', 'damaged_transit') NOT NULL,
    customer_comments TEXT,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (order_id) REFERENCES orders(order_id),
    FOREIGN KEY (customer_id) REFERENCES users(user_id));
CREATE TABLE rma_items (
    rma_item_id INT PRIMARY KEY AUTO_INCREMENT,
    rma_id INT NOT NULL,
    order_item_id INT NOT NULL,
    product_id INT NOT NULL,
    quantity_returned INT NOT NULL,
    FOREIGN KEY (rma_id) REFERENCES rma_requests(rma_id) ON DELETE CASCADE,
    FOREIGN KEY (order_item_id) REFERENCES order_items(order_item_id),
    FOREIGN KEY (product_id) REFERENCES products(product_id));
CREATE TABLE rma_inspections (
    inspection_id INT PRIMARY KEY AUTO_INCREMENT,
    rma_item_id INT NOT NULL,
    warehouse_id INT NOT NULL,
    inspected_qty INT NOT NULL,
    disposition ENUM('restock_to_lot', 'scrap_damaged', 'return_to_supplier') NOT NULL,
    inspection_notes TEXT,
    inspected_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (rma_item_id) REFERENCES rma_items(rma_item_id) ON DELETE CASCADE,
    FOREIGN KEY (warehouse_id) REFERENCES warehouses(warehouse_id));
CREATE TABLE stock_counts (
    count_id INT PRIMARY KEY AUTO_INCREMENT,
    count_reference VARCHAR(100) UNIQUE NOT NULL,
    warehouse_id INT NOT NULL,
    audit_status ENUM('draft', 'in_progress', 'submitted', 'approved_adjusted', 'rejected') DEFAULT 'draft',
    counted_by_user_id INT NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    completed_at TIMESTAMP NULL,
    FOREIGN KEY (warehouse_id) REFERENCES warehouses(warehouse_id),
    FOREIGN KEY (counted_by_user_id) REFERENCES users(user_id));
CREATE TABLE stock_count_items (
    count_item_id INT PRIMARY KEY AUTO_INCREMENT,
    count_id INT NOT NULL,
    lot_stock_id INT NOT NULL,
    system_qty INT NOT NULL,
    physical_qty_counted INT NOT NULL,
    variance INT GENERATED ALWAYS AS (physical_qty_counted - system_qty) STORED,
    FOREIGN KEY (count_id) REFERENCES stock_counts(count_id) ON DELETE CASCADE,
    FOREIGN KEY (lot_stock_id) REFERENCES inventory_lot_stock(lot_stock_id));
CREATE TABLE inventory_write_offs (
    write_off_id INT PRIMARY KEY AUTO_INCREMENT,
    count_item_id INT NULL,
    lot_stock_id INT NOT NULL,
    quantity_written_off INT NOT NULL,
    reason_code ENUM('theft_shrinkage', 'expired_spoilage', 'warehouse_damage', 'administrative_error') NOT NULL,
    financial_loss_value DECIMAL(10,2) NOT NULL,
    approved_by_user_id INT NOT NULL,
    approved_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (count_item_id) REFERENCES stock_count_items(count_item_id),
    FOREIGN KEY (lot_stock_id) REFERENCES inventory_lot_stock(lot_stock_id),
    FOREIGN KEY (approved_by_user_id) REFERENCES users(user_id));
    -- ====================================================================
    -- LAYER 8: SUPPLIER FINANCES & ALERTS
    -- ====================================================================
CREATE TABLE supplier_invoices (
    invoice_id INT PRIMARY KEY AUTO_INCREMENT,
    invoice_number VARCHAR(100) UNIQUE NOT NULL,
    po_id INT,
    invoice_date DATE NOT NULL,
    total_amount_billed DECIMAL(10,2) NOT NULL,
    match_status ENUM('pending', 'matched', 'flagged_discrepancy', 'approved_for_payment') DEFAULT 'pending',
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (po_id) REFERENCES purchase_orders(po_id));
CREATE TABLE supplier_invoice_items (
    invoice_item_id INT PRIMARY KEY AUTO_INCREMENT,
    invoice_id INT,product_id INT,
    quantity_billed INT NOT NULL,
    unit_price_billed DECIMAL(10,2) NOT NULL,
    FOREIGN KEY (invoice_id) REFERENCES supplier_invoices(invoice_id) ON DELETE CASCADE,
    FOREIGN KEY (product_id) REFERENCES products(product_id));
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