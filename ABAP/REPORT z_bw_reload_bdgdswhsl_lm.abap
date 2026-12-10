REPORT z_bw_reload_bdgdswhsl_lm.

CONSTANTS:
  lc_wait_interval TYPE i VALUE 5,   " Polling interval in seconds
  lc_max_wait_sec  TYPE i VALUE 900. " Timeout limit: 15 minutes (900 seconds)

" Selection screen parameters
SELECTION-SCREEN BEGIN OF BLOCK b1 WITH FRAME TITLE TEXT-001.
  PARAMETERS:
    p_alias TYPE zbw_adso_reload-proc_alias OBLIGATORY, " Process alias from ZBW_ADSO_RELOAD
    p_refdt TYPE sy-datum DEFAULT sy-datum OBLIGATORY,  " Reference date (defaults to today)
    p_force AS CHECKBOX DEFAULT abap_false,             " Check to bypass run day & duplicate checks
    p_test  AS CHECKBOX DEFAULT abap_false.             " Dry Run: simulate logic without changing data
SELECTION-SCREEN END OF BLOCK b1.

DATA:
  ls_cfg          TYPE zbw_adso_reload,
  lv_day          TYPE numc2,
  lv_curr_yyyymm  TYPE zbw_adso_reload-last_done_ym,
  lv_first_day_lm TYPE sy-datum,
  lv_last_day_lm  TYPE sy-datum,
  lt_thx_sel      TYPE rsdrd_thx_sel,
  ls_thx_sel      TYPE rsdrd_sx_sel,
  ls_range        TYPE rsdrd_s_range,
  lt_msg          TYPE rs_t_msg,
  lo_dtp          TYPE REF TO cl_rsbk_dtp,
  lo_request      TYPE REF TO cl_rsbk_request,
  lv_requid       TYPE c LENGTH 30,
  lv_dtp_state    TYPE rsbkrequest-ustate,
  lv_waited_sec   TYPE i.

START-OF-SELECTION.

  " Read active configuration for the specified process alias
  SELECT SINGLE *
    FROM zbw_adso_reload
    INTO @ls_cfg
    WHERE proc_alias = @p_alias
      AND active     = @abap_true.

  IF sy-subrc <> 0.
    MESSAGE |Active configuration for alias '{ p_alias }' not found in ZBW_ADSO_RELOAD.| TYPE 'E'.
  ENDIF.

  IF ls_cfg-adso_name IS INITIAL OR ls_cfg-dtp_id IS INITIAL OR ls_cfg-date_field IS INITIAL.
    MESSAGE |Incomplete configuration for alias '{ p_alias }' in ZBW_ADSO_RELOAD (check ADSO, DTP, Date Field).| TYPE 'E'.
  ENDIF.

  " Extract the 2-digit day and 6-digit YYYYMM from reference date
  lv_day         = p_refdt+6(2).
  lv_curr_yyyymm = p_refdt+0(6).

  " 1. Check: run only on the configured day and only if not yet completed for the current YYYYMM
  IF p_force = abap_false.
    IF lv_day <> ls_cfg-run_day.
      WRITE: / 'Reference day of the month:', lv_day, '(<>', ls_cfg-run_day, '). Execution is not required.'.
      RETURN.
    ENDIF.

    IF ls_cfg-last_done_ym = lv_curr_yyyymm.
      WRITE: / 'Reload for alias', p_alias, 'and period', lv_curr_yyyymm,
               'was already completed (LAST_DONE_YM =', ls_cfg-last_done_ym, '). Skipping.'.
      RETURN.
    ENDIF.

    WRITE: / 'Condition met (day =', ls_cfg-run_day, ', not yet executed for', lv_curr_yyyymm, '). Starting processing...'.
  ELSE.
    WRITE: / 'Bypass mode (p_force = X): Skipping run day and duplicate checks. Reference date:', p_refdt.
  ENDIF.

  " 2. Calculate previous month boundaries (first and last day) relative to reference date
  lv_last_day_lm      = p_refdt.
  lv_last_day_lm+6(2) = '01'.               " 1st day of the reference month
  lv_last_day_lm      = lv_last_day_lm - 1. " Last day of the previous month

  lv_first_day_lm      = lv_last_day_lm.
  lv_first_day_lm+6(2) = '01'.              " 1st day of the previous month

  WRITE: / 'Process Alias :', ls_cfg-proc_alias, '| Description:', ls_cfg-description.
  WRITE: / 'Deletion period for the previous month:', lv_first_day_lm, '-', lv_last_day_lm.

  " Check Dry Run mode: stop before modifying data, triggering DTP, or updating ZBW_ADSO_RELOAD
  IF p_test = abap_true.
    WRITE: / '--- DRY RUN / SIMULATION MODE (p_test = X) ---'.
    WRITE: / 'Target ADSO   :', ls_cfg-adso_name, '| Filter field:', ls_cfg-date_field.
    WRITE: / 'Target DTP    :', ls_cfg-dtp_id.
    WRITE: / 'Last Done YM  :', ls_cfg-last_done_ym.
    WRITE: / 'Simulation completed successfully. No data or configuration entries were modified.'.
    RETURN.
  ENDIF.

  " 3. Build selection criteria for selective deletion from ADSO
  CLEAR: ls_thx_sel, ls_range.
  ls_thx_sel-iobjnm = ls_cfg-date_field.

  ls_range-sign   = 'I'.
  ls_range-option = 'BT'.
  ls_range-low    = lv_first_day_lm.
  ls_range-high   = lv_last_day_lm.

  INSERT ls_range INTO TABLE ls_thx_sel-t_range.
  INSERT ls_thx_sel INTO TABLE lt_thx_sel.

  " Execute Selective Deletion
  CALL FUNCTION 'RSDRD_SEL_DELETION'
    EXPORTING
      i_datatarget      = ls_cfg-adso_name
      i_thx_sel         = lt_thx_sel
      i_del_activ       = abap_true  " Delete from active table
      i_del_update      = abap_false
      i_del_change      = abap_false
      i_authority_check = abap_false
      i_mode            = 'C'        " Deletion mode (C - immediately)
      " Threshold ratio (0.1 = 10% of total table rows): if exceeded, DB switches from
      " row-by-row DELETE to copying remaining data into a shadow table to avoid log overflow
      i_threshold       = '0.1'
      i_parallel_degree = 1
      i_no_logging      = abap_false
      i_no_commit       = abap_false
    CHANGING
      c_t_msg           = lt_msg
    EXCEPTIONS
      x_message         = 1
      inherited_error   = 2
      invalid_type      = 3
      OTHERS            = 4.

  IF sy-subrc <> 0.
    WRITE: / 'Error during selective deletion from ADSO! SY-SUBRC =', sy-subrc.
    LOOP AT lt_msg INTO DATA(ls_msg).
      WRITE: / ls_msg-msgty, ls_msg-msgid, ls_msg-msgno, ls_msg-msgv1, ls_msg-msgv2.
    ENDLOOP.
    MESSAGE |Error while deleting data from ADSO { ls_cfg-adso_name }| TYPE 'E'.
  ENDIF.

  WRITE: / 'Data from ADSO', ls_cfg-adso_name, 'for the previous month has been successfully deleted.'.

  " 4. Trigger DTP execution, wait for completion (max 15 min), clean up on error/timeout, and activate
  TRY.
      lo_dtp = cl_rsbk_dtp=>factory( ls_cfg-dtp_id ).
      lo_request = lo_dtp->create_request( ).
      lv_requid = lo_request->get_requid30( ).

      " Start DTP background job
      lo_request->doit( ).
      WRITE: / 'DTP', ls_cfg-dtp_id, 'started. Request ID:', lv_requid.

      CLEAR lv_waited_sec.

      " Wait loop while the request is in active/yellow status
      DO.
        WAIT UP TO lc_wait_interval SECONDS.
        lv_waited_sec = lv_waited_sec + lc_wait_interval.

        " Instantiate a fresh request object from DB to bypass in-memory instance buffering
        " and fetch the latest status updated by the asynchronous DTP background job
        lo_request = cl_rsbk_request=>create_from_db( i_requid = lv_requid ).
        lv_dtp_state = lo_request->get_ustate( ).

        " Exit loop if request finished (green, red, or cancelled/deleted)
        IF lv_dtp_state = rsbc_c_ustate-green
           OR lv_dtp_state = rsbc_c_ustate-red
           OR lv_dtp_state = rsbc_c_ustate-deleted.
          EXIT.
        ENDIF.

        " Check 15-minute timeout limit: abort background jobs, force RED status, and delete request
        IF lv_waited_sec >= lc_max_wait_sec.
          WRITE: / 'Timeout reached (15 minutes). Aborting background jobs for request:', lv_requid.

          " 1) Find and abort active background jobs (BIDTPR_*) associated with this DTP request
          DATA(lv_req_str) = CONV string( lv_requid ).
          CONDENSE lv_req_str NO-GAPS.
          DATA(lv_job_pattern) = |BIDTPR_{ lv_req_str }%|.

          SELECT jobname, jobcount
            FROM tbtco
            INTO TABLE @DATA(lt_jobs)
            WHERE jobname LIKE @lv_job_pattern
              AND status  = 'R'. " Running jobs only

          LOOP AT lt_jobs INTO DATA(ls_job).
            CALL FUNCTION 'BP_JOB_ABORT'
              EXPORTING
                jobcount           = ls_job-jobcount
                jobname            = ls_job-jobname
              EXCEPTIONS
                no_abort_privilege = 1
                job_doesnt_exist   = 2
                job_not_active     = 3
                OTHERS             = 4.
          ENDLOOP.

          " 2) Poll up to 30 seconds until all aborted jobs leave 'Running' (R) state and release locks
          DO 15 TIMES.
            SELECT COUNT( * )
              FROM tbtco
              INTO @DATA(lv_running_jobs)
              WHERE jobname LIKE @lv_job_pattern
                AND status  = 'R'.

            IF lv_running_jobs = 0.
              EXIT. " All jobs stopped and DB/enqueue locks released
            ENDIF.

            WAIT UP TO 2 SECONDS.
          ENDDO.

          " 3) Re-read request from DB, force RED status, and delete from ADSO
          lo_request = cl_rsbk_request=>create_from_db( i_requid = lv_requid ).
          IF lo_request->get_ustate( ) <> rsbc_c_ustate-deleted.
            lo_request->set_ustate_red( ).
            lo_request->delete( ).
            COMMIT WORK AND WAIT.
          ENDIF.

          WRITE: / 'Timed-out yellow request', lv_requid, 'was aborted, set to RED, and deleted.'.
          MESSAGE 'DTP execution timed out after 15 minutes; yellow request was aborted and deleted' TYPE 'E'.
        ENDIF.
      ENDDO.

      WRITE: / 'DTP finished. Final status:', lv_dtp_state.

      " If DTP ended with a red status, delete the request so it does not block ADSO activation
      IF lv_dtp_state = rsbc_c_ustate-red.
        WRITE: / 'DTP request is RED. Deleting request from ADSO to prevent activation lock...'.
        lo_request->delete( ).
        COMMIT WORK AND WAIT.
        WRITE: / 'Red request', lv_requid, 'has been deleted from ADSO.'.
        MESSAGE 'DTP finished with an error (red status); request was deleted' TYPE 'E'.
      ELSEIF lv_dtp_state <> rsbc_c_ustate-green.
        MESSAGE 'DTP was cancelled or ended in an unexpected state' TYPE 'E'.
      ENDIF.

      " 5. Activate the loaded green request(s) in ADSO
      WRITE: / 'Starting ADSO activation for:', ls_cfg-adso_name.

      DATA(lo_act_api) = cl_rsdso_activate_api=>create( i_adsonm = ls_cfg-adso_name ).
      DATA(lt_act_req_tsn) = lo_act_api->activate_all( ).

      COMMIT WORK AND WAIT.
      WRITE: / 'Data in ADSO', ls_cfg-adso_name, 'has been successfully activated.'.

      " 6. Save successful execution period (YYYYMM) in ZBW_ADSO_RELOAD to prevent duplicate runs
      UPDATE zbw_adso_reload
          SET last_done_ym = @lv_curr_yyyymm
          WHERE proc_alias   = @p_alias.
      IF sy-subrc = 0.
        COMMIT WORK AND WAIT.
        WRITE: / 'ZBW_ADSO_RELOAD updated for alias', p_alias, 'with LAST_DONE_YM =', lv_curr_yyyymm.
      ELSE.
        WRITE: / 'WARNING: Failed to update LAST_DONE_YM in ZBW_ADSO_RELOAD for alias', p_alias.
      ENDIF.
  CATCH cx_rs_static_check INTO DATA(lx_error).
    DATA(lv_err_text) = lx_error->get_text( ).
    WRITE: / 'Error during DTP or ADSO activation processing:', lv_err_text.
    MESSAGE lv_err_text TYPE 'E'.
  ENDTRY.