# SAP BW Service ABAP Utilities

Service ABAP programs for daily SAP BW Process Chains (`RSPC`) that automate data loads, ADSO cleanup, and DTP monitoring.

## Programs Included

### 1. Monthly ADSO Reload ([`Z_BW_RELOAD_BDGDSWHSL_LM`](</ABAP/REPORT z_bw_reload_bdgdshwsl_lm.abap>))

An ABAP utility for **SAP BW 7.4 / 7.5 on HANA** that automates prior-month data reloads into any configured ADSO using control table `ZBW_ADSO_RELOAD`.

#### Business Context
When accountants edit waybills retroactively in **1C**, the export generates brand-new technical keys (`UIDDocument` and `Line`) instead of updating old rows. Because SAP BW loads records by technical key, modified rows arrive alongside outdated entries.

These **phantom duplicates** cannot be caught by standard delta logic because retroactive edits also change material names, dates, quantities, and financial amounts (sales, supplier cost, markup, VAT). To purge them after period close without straining HANA, this tool runs a monthly slice refresh: deleting the previous month and reloading it cleanly.

#### Execution Flow
1. **Config Lookup (`ZBW_ADSO_RELOAD`)**: Fetches active settings for `P_ALIAS` (`ACTIVE = 'X'`), stopping if missing or incomplete.
2. **Schedule & Duplicate Check**: Runs only on `RUN_DAY` (default `25`) when `LAST_DONE_YM` differs from current `YYYYMM` (unless `P_FORCE = 'X'`).
3. **Date Window**: Computes the first and last calendar days of the previous month from `P_REFDT`.
4. **Selective Deletion (`RSDRD_SEL_DELETION`)**: Purges prior-month rows from `ADSO_NAME` using `DATE_FIELD`.
5. **DTP Run & Polling (`CL_RSBK_DTP`)**: Launches `DTP_ID` asynchronously and checks status every 5 seconds.
6. **Timeout & Lock Guard (900s)**: If hung past 15 minutes, finds `BIDTPR_<REQUID>%` jobs in `TBTCO`, cancels them via `BP_JOB_ABORT`, waits for locks to clear, sets status to RED, and deletes the request. Failed red requests are also removed immediately.
7. **Activation & State Save**: Activates green requests via `CL_RSDSO_ACTIVATE_API` and writes current `YYYYMM` to `LAST_DONE_YM`.

#### Control Table (`ZBW_ADSO_RELOAD`)
* `PROC_ALIAS` (Key, `CHAR20`): Process identifier passed via `P_ALIAS` (e.g., `RP_WH`).
* `DESCRIPTION` (`TEXT60`): Business description of the load flow.
* `ADSO_NAME` (`RSOADSONM`): Target ADSO technical name.
* `DTP_ID` (`RSBKDTPNM`): Technical ID of the reload DTP.
* `DATE_FIELD` (`RSIOBJNM`): Calendar date InfoObject for selective deletion (e.g., `0CALDAY`).
* `RUN_DAY` (`NUMC2`): Scheduled day of the month (default `25`).
* `LAST_DONE_YM` (`NUM06`): Last completed `YYYYMM` period updated automatically.
* `ACTIVE` (`CHAR1`): `'X'` enables the configuration row.

#### Selection Screen Parameters
* `P_ALIAS` (`CHAR20`, Mandatory): Process alias key from `ZBW_ADSO_RELOAD` (supports `F4` value help).
* `P_REFDT` (`SY-DATUM`, Default `SY-DATUM`): Base date for checking `RUN_DAY` and finding prior-month dates.
* `P_FORCE` (`CHAR1`, Checkbox): Skips day-of-month and duplicate-run checks for manual reruns.
* `P_TEST` (`CHAR1`, Checkbox): Simulates validation and date math without changing data or config rows.

#### Deployment Steps
1. **Dictionary & Maintenance (`SE11` / `SM30`)**: Activate transparent table `ZBW_ADSO_RELOAD` with a single-step maintenance view, then add active rows (`ACTIVE = 'X'`) for each flow (e.g., `RP_WH`, `PP_WH`).

2. **ABAP Program (`SE38`)**: Create and activate `Z_BW_RELOAD_BDGDSWHSL_LM`, then maintain selection texts (`P_ALIAS`, `P_REFDT`, `P_FORCE`, `P_TEST`) and block title `TEXT-001`.

3. **Variants (`SE38`)**: Create a dedicated variant per alias (e.g., `RP_WH`) with `P_ALIAS` filled, `P_FORCE`/`P_TEST` unchecked, `Protect Variant` enabled, and `P_REFDT` bound to dynamic variable **Current Date** (`D`).

  <img width="1083" height="399" alt="изображение" src="https://github.com/user-attachments/assets/cf51a596-6061-4ef5-b63d-a88664374a95" />

4. **Process Chain (`RSPC`)**: Insert an **ABAP Program** step using the alias variant. No extra DTP or activation steps are needed afterward.


#### Required Authorizations
* **ADSO & DTP**: Selective deletion (`S_RS_ADSO` / `S_RS_ICUBE`) and DTP execution/request cleanup (`S_RS_DTP`).
* **Background Jobs**: Job cancellation (`S_BTCH_JOB` with `DELE` or `S_BTCH_ADM`) so `BP_JOB_ABORT` can stop hung workers.
* **Custom Table**: Read and update rights on `ZBW_ADSO_RELOAD` (`S_TABU_DIS` / `S_TABU_NAM`).

