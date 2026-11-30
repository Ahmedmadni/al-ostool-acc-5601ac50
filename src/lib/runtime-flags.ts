/**
 * Runtime switches remain fail-closed until the matching Supabase package has
 * been executed and verified. Blank values in .env.example intentionally mean
 * false.
 */
export const ONEXA_PROVISIONING_ENABLED =
  import.meta.env.VITE_ENABLE_ONEXA_PROVISIONING === "true";
export const ONEXA_POSTING_ENABLED =
  import.meta.env.VITE_ENABLE_ONEXA_POSTING === "true";
// The three extra accounting-inbox projection columns exist only after Gate64.
export const ONEXA_APPROVAL_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_APPROVAL_POSTING === "true";

export const ONEXA_MANUAL_JOURNALS_ENABLED =
  ONEXA_POSTING_ENABLED && import.meta.env.VITE_ENABLE_ONEXA_MANUAL_JOURNALS === "true";
export const ONEXA_WORKSPACE_ACCOUNTANT_ACTIVATION_ENABLED =
  import.meta.env.VITE_ENABLE_ONEXA_WORKSPACE_ACCOUNTANT_ACTIVATION === "true";
export const ONEXA_SALES_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_SALES_POSTING === "true";
export const ONEXA_PROCUREMENT_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_PROCUREMENT_POSTING === "true";
export const ONEXA_PAYROLL_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_PAYROLL_POSTING === "true";
export const ONEXA_ASSET_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_ASSET_POSTING === "true";

export const ONEXA_CUSTOMER_RECEIPT_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_CUSTOMER_RECEIPT_POSTING === "true";

export const ONEXA_SUPPLIER_PAYMENT_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_SUPPLIER_PAYMENT_POSTING === "true";

export const ONEXA_BANK_TRANSFER_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_BANK_TRANSFER_POSTING === "true";

export const ONEXA_PROJECT_COST_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_PROJECT_COST_POSTING === "true";

export const ONEXA_FLEET_TRIP_COST_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_FLEET_TRIP_COST_POSTING === "true";

export const ONEXA_INVENTORY_POSTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_INVENTORY_POSTING === "true";

// The Gate66 legacy writer explicitly refuses ONEXA SaaS tenants and can
// duplicate costs already recorded in G42/procurement/payroll/inventory.
// This fixed safety barrier intentionally ignores a mistakenly enabled env
// flag. Native G73/G74 maintenance attribution is a separate, READ-ONLY path.
// Re-enable ONLY after a new tenant-aware publisher and independent finance UAT.
export const ONEXA_LEGACY_MAINTENANCE_COST_WRITER_ALLOWED = false;
export const ONEXA_MAINTENANCE_COST_POSTING_ENABLED =
  ONEXA_LEGACY_MAINTENANCE_COST_WRITER_ALLOWED &&
  ONEXA_PROJECT_COST_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_MAINTENANCE_COST_POSTING === "true";

// Disabled until Gate 71 schema, tenant-specific mappings and negative tests pass.
export const ONEXA_TENANT_COMPANY_SCOPES_ENABLED =
  import.meta.env.VITE_ENABLE_ONEXA_TENANT_COMPANY_SCOPES === "true";

// Native work orders require the tenant/company RBAC bridge (Gate 71) and
// separately accepted Gate 72/73 schemas. Blank flags remain fail-closed.
export const ONEXA_NATIVE_WORK_ORDERS_ENABLED =
  ONEXA_TENANT_COMPANY_SCOPES_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_NATIVE_WORK_ORDERS === "true";

// Gate74 is READ-ONLY attribution of already posted Gate42 costs, never a
// second maintenance accrual. Activate only after finance/UAT postchecks.
export const ONEXA_NATIVE_COST_ATTRIBUTION_ENABLED =
  ONEXA_NATIVE_WORK_ORDERS_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_NATIVE_COST_ATTRIBUTION === "true";

// Gate75 source evidence and G42 draft preparation stay OFF until G42/G64,
// G71-G75 staging SQL/UAT, and independent finance review are accepted.
export const ONEXA_NATIVE_UNPAID_SOURCES_ENABLED =
  ONEXA_NATIVE_COST_ATTRIBUTION_ENABLED &&
  ONEXA_PROJECT_COST_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_NATIVE_UNPAID_SOURCES === "true";

export const ONEXA_LEASE_ACCOUNTING_ENABLED =
  ONEXA_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_LEASE_ACCOUNTING === "true";

export const ONEXA_LEASE_RECONCILIATION_ENABLED =
  ONEXA_LEASE_ACCOUNTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_LEASE_RECONCILIATION === "true";

export const ONEXA_LEASE_PROPERTY_REPORT_ENABLED =
  ONEXA_LEASE_ACCOUNTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_LEASE_PROPERTY_REPORT === "true";

export const ONEXA_LEASE_AGING_ENABLED =
  ONEXA_LEASE_PROPERTY_REPORT_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_LEASE_AGING === "true";

export const ONEXA_RUNTIME_READINESS = {
  provisioning: ONEXA_PROVISIONING_ENABLED,
  posting: ONEXA_POSTING_ENABLED,
  approvalPosting: ONEXA_APPROVAL_POSTING_ENABLED,
  manualJournals: ONEXA_MANUAL_JOURNALS_ENABLED,
  workspaceAccountantActivation: ONEXA_WORKSPACE_ACCOUNTANT_ACTIVATION_ENABLED,
  salesPosting: ONEXA_SALES_POSTING_ENABLED,
  procurementPosting: ONEXA_PROCUREMENT_POSTING_ENABLED,
  payrollPosting: ONEXA_PAYROLL_POSTING_ENABLED,
  assetPosting: ONEXA_ASSET_POSTING_ENABLED,
  customerReceiptPosting: ONEXA_CUSTOMER_RECEIPT_POSTING_ENABLED,
  supplierPaymentPosting: ONEXA_SUPPLIER_PAYMENT_POSTING_ENABLED,
  bankTransferPosting: ONEXA_BANK_TRANSFER_POSTING_ENABLED,
  projectCostPosting: ONEXA_PROJECT_COST_POSTING_ENABLED,
  fleetTripCostPosting: ONEXA_FLEET_TRIP_COST_POSTING_ENABLED,
  inventoryPosting: ONEXA_INVENTORY_POSTING_ENABLED,
  maintenanceCostPosting: ONEXA_MAINTENANCE_COST_POSTING_ENABLED,
  tenantCompanyScopes: ONEXA_TENANT_COMPANY_SCOPES_ENABLED,
  nativeWorkOrders: ONEXA_NATIVE_WORK_ORDERS_ENABLED,
  nativeCostAttribution: ONEXA_NATIVE_COST_ATTRIBUTION_ENABLED,
  nativeUnpaidSources: ONEXA_NATIVE_UNPAID_SOURCES_ENABLED,
  leaseAccounting: ONEXA_LEASE_ACCOUNTING_ENABLED,
  leaseReconciliation: ONEXA_LEASE_RECONCILIATION_ENABLED,
  leasePropertyReport: ONEXA_LEASE_PROPERTY_REPORT_ENABLED,
  leaseAging: ONEXA_LEASE_AGING_ENABLED,
} as const;

// Read-only B4 trial balance preview, separate from imported statements.
// Keep disabled until the report RPC and tenant/entity acceptance are verified.
export const ONEXA_B4_TRIAL_BALANCE_ENABLED =
  import.meta.env.VITE_ENABLE_ONEXA_B4_TRIAL_BALANCE === "true";

// Read-only fiscal diagnostics, independently disabled until Staging acceptance.
export const ONEXA_B4_CLOSE_DIAGNOSTIC_ENABLED = ONEXA_B4_TRIAL_BALANCE_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_B4_CLOSE_DIAGNOSTIC === "true";

// Independent, read-only/manual control-account comparison; disabled pending UAT.
export const ONEXA_B4_CONTROL_COMPARISON_ENABLED = ONEXA_B4_TRIAL_BALANCE_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_B4_CONTROL_COMPARISON === "true";

// Independent manual count preview, default off until real Staging acceptance.
export const ONEXA_INVENTORY_COUNT_PREVIEW_ENABLED = ONEXA_INVENTORY_POSTING_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_INVENTORY_COUNT_PREVIEW === "true";

// Review evidence only: never enables adjustment posting.
export const ONEXA_INVENTORY_COUNT_REVIEW_ENABLED = ONEXA_INVENTORY_COUNT_PREVIEW_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_INVENTORY_COUNT_REVIEW === "true";

// Shortage journal proposal only; never enables posting.
export const ONEXA_INVENTORY_SHORTAGE_PREVIEW_ENABLED = ONEXA_INVENTORY_COUNT_REVIEW_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_INVENTORY_SHORTAGE_PREVIEW === "true";

// Independently reviewed excess valuation and unposted journal preview.
export const ONEXA_INVENTORY_EXCESS_VALUATION_ENABLED = ONEXA_INVENTORY_COUNT_REVIEW_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_INVENTORY_EXCESS_VALUATION === "true";

// Saved adjustment proposals and review only; never enables stock/GL posting.
export const ONEXA_INVENTORY_ADJUSTMENT_PROPOSAL_ENABLED = ONEXA_INVENTORY_COUNT_REVIEW_ENABLED &&
  import.meta.env.VITE_ENABLE_ONEXA_INVENTORY_ADJUSTMENT_PROPOSAL === "true";
