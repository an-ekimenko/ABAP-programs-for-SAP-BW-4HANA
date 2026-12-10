# SAP BW Service ABAP Programs for Daily ETL Process Chains

This repository contains service ABAP utility programs used in daily SAP BW Process Chains (`RSPC`) to orchestrate, monitor, and maintain data loads from external source systems.

---

## 📦 Programs Included

### 1. SAP BW ADSO Monthly Reload Automation ([`Z_BW_RELOAD_BDGDSWHSL_LM`](./ABAP/REPORT%20z_bw_reload_bdgdshwsl_lm.abap))

An ABAP utility program for **SAP BW 7.4 / 7.5 on HANA** designed to automate the monthly reload of previous-month data into an Advanced DataStore Object (ADSO). It handles selective deletion, asynchronous Data Transfer Process (DTP) orchestration, timeout cleanup to prevent ADSO activation locks, and programmatic request activation.

#### 💡 Why This Program Is Needed (Business Context)
When accountants retroactively edit or correct waybill line items in the external **1C** system, its export mechanism generates completely new technical keys (`UID` and `Line`) for the modified record instead of updating the existing ones. Because SAP BW relies on these technical keys for data ingestion, the corrected line item is loaded as a brand-new entity alongside the obsolete record.

This creates **phantom duplicates** that are nearly impossible to detect or reconcile through standard delta or deduplication logic, as retroactive edits frequently alter core business attributes at the same time—including the **material (nomenclature) name, waybill date, quantity, and key financial figures** (sales amount, supplier amount, markup, VAT amount, etc.). To purge these phantom records after the accounting period closes without straining SAP HANA with frequent full reloads, this utility automates a scheduled monthly slice refresh: selectively deleting the previous month's data and cleanly reloading it from the staging table.

#### 📋 Overview & Business Logic

When scheduled inside an SAP BW Process Chain (`RSPC`), the program performs the following steps:

1. **Schedule & Idempotency Guard (`TVARVC`)**:
   * Executes only on the **25th day of the month** (unless bypassed manually).
   * Checks the `Z_BW_BDGDSWHSL_LM_DONE` parameter in table `TVARVC` (`STVARV`). If the current period (`YYYYMM`) is already recorded, execution is skipped to prevent duplicate reloads on the same day.
2. **Previous Month Boundary Calculation**:
   * Dynamically determines the first and last calendar dates of the previous month relative to the reference date (`p_refdt`).
3. **Selective Deletion (`RSDRD_SEL_DELETION`)**:
   * Deletes existing records for the calculated previous-month range from the active table of ADSO `BDGDSWHSL` based on `0CALDAY`.
4. **DTP Execution & Monitoring (`CL_RSBK_DTP` / `CL_RSBK_REQUEST`)**:
   * Triggers DTP `DTP_00O2TH6BR5X69YG0D3PSXUU7N` asynchronously and retrieves its 30-character TSN request ID (`get_requid30`).
   * Polls the database every **5 seconds** (`create_from_db`) until the request finishes.
5. **Queue Protection & Timeout Handling (15 Minutes)**:
   * **On Timeout (> 900s)**: Queries `TBTCO` for active background worker jobs (`BIDTPR_<REQUID>%`), aborts them via `BP_JOB_ABORT`, waits up to 30 seconds for database/enqueue locks to release, forces the request to RED (`set_ustate_red`), and deletes it.
   * **On Red Status**: Immediately deletes the failed request (`delete`) and commits (`COMMIT WORK AND WAIT`) so it does not block subsequent ADSO activations from other source systems.
6. **ADSO Request Activation (`CL_RSDSO_ACTIVATE_API`)**:
   * Activates loaded green requests in ADSO `BDGDSWHSL` via `activate_all( )`.
7. **State Persistence**:
   * Records the completed `YYYYMM` period into `TVARVC` (`Z_BW_BDGDSWHSL_LM_DONE`).

#### ⚙️ Technical Configuration

Key constants defined at the top of `Z_BW_RELOAD_BDGDSWHSL_LM`:

| Constant | Default Value | Description |
| :--- | :--- | :--- |
| `LC_ADSO_NAME` | `'BDGDSWHSL'` | Target Advanced DSO technical name |
| `LC_DTP_ID` | `'DTP_00O2TH6BR5X69YG0D3PSXUU7N'` | DTP technical ID used to reload data |
| `LC_DATE_FIELD` | `'0CALDAY'` | Date InfoObject / field used for selective deletion |
| `LC_TVARVC_NAME` | `'Z_BW_BDGDSWHSL_LM_DONE'` | Parameter name in `TVARVC` tracking the last processed `YYYYMM` |
| `LC_WAIT_INTERVAL` | `5` | DTP status polling interval (in seconds) |
| `LC_MAX_WAIT_SEC` | `900` | Maximum wait timeout before aborting hung DTP jobs (15 minutes) |

#### 🖥️ Selection Screen Parameters

| Parameter | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `P_REFDT` | `SY-DATUM` | `SY-DATUM` | Reference date used to check the 25th day and calculate the previous month |
| `P_FORCE` | `CHAR1` (Checkbox) | `''` | Bypasses the `day = 25` and `TVARVC` duplicate-run checks (for manual reruns) |
| `P_TEST` | `CHAR1` (Checkbox) | `''` | **Dry Run / Simulation mode**: validates dates and conditions without deleting data, running DTP, or updating `TVARVC` |

#### 🚀 Setup & Deployment Guide

##### 1. Create the Program (`SE38`)
1. Create an executable program named `Z_BW_RELOAD_BDGDSWHSL_LM` in transaction `SE38`.
2. Paste the ABAP source code and activate (`Ctrl+F3`).
3. Maintain selection texts (`Goto -> Text Elements -> Selection Texts`):
   * `TEXT-001` (Text Symbols): `Execution Parameters`
   * `P_REFDT`: `Reference Date`
   * `P_FORCE`: `Bypass 25th Day & TVARVC Check`
   * `P_TEST`: `Simulation Mode (Dry Run)`

##### 2. Initialize `TVARVC` Parameter (`STVARV`)
1. Open transaction `STVARV` and switch to edit mode on the **Parameter** tab.
2. Create parameter `Z_BW_BDGDSWHSL_LM_DONE` with an empty initial value and save.

##### 3. Configure Program Variants (`SE38`)
* **`PROD` Variant (for Process Chains)**:
  * Leave `P_FORCE` and `P_TEST` unchecked.
  * In Variant Attributes, set `P_REFDT` Selection Variable to **`D` (Dynamic Date Calculation)** -> **`Current Date`**.
* **`TEST` Variant (for Dry Runs)**:
  * Check both `P_FORCE` and `P_TEST`.
  * Set `P_REFDT` to **`D` (Dynamic Date Calculation)** -> **`Current Date`**.

##### 4. Integrate into Process Chain (`RSPC`)
1. Open your target Process Chain in `RSPC`.
2. Under **General Services**, drag the **ABAP Program** process type into the chain.
3. Assign program `Z_BW_RELOAD_BDGDSWHSL_LM` with variant **`PROD`**.
4. Connect preceding/succeeding steps and activate the chain. *(No separate DTP or ADSO Activation steps are required after this program, as both are handled internally).*

#### 🔐 Required Authorizations

Ensure the background execution user (e.g., `ALEREMOTE` / `BWREMOTE`) has permissions for:
* Selective deletion on ADSO `BDGDSWHSL` (`S_RS_ADSO` / `S_RS_ICUBE`).
* DTP execution and request deletion (`S_RS_DTP`).
* Background job cancellation (`S_BTCH_JOB` with action `DELE` / `S_BTCH_ADM`) to allow `BP_JOB_ABORT` on timed-out DTP workers.
* Table maintenance access for `TVARVC`.
