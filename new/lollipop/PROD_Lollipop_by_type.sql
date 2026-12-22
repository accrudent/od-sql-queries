-- Machine: Lollipop Dental (Open Dental with clinics)
-- VARIANT: year-to-date by month, one row per location AND provider type per month, from January 1 through the PREVIOUS month.
-- No prior-period-adjustment (PPA) logic: every transaction is reported in the month it belongs to (eff_date).
-- LOCATION BASIS: like Hex, each transaction goes to the clinic where it happened (the ClinicNum on the procedure, claim payment, adjustment
--   or payment split itself), NOT the patient's / guarantor's clinic.
-- TYPE (like Hex "Production by Type"): 'OS' when the transaction's provider is one of the oral surgeons mapped as Provider Type = OS in
--   Hex's lollipop_provider_grouped file; everything else (Pedo, Ortho, GA, unknown provider) is 'Pedo'. The provider is the one on the
--   transaction itself (procedurelog / claimproc / adjustment / paysplit .ProvNum), matched on provider.Abbr + location like Hex's doctor_code + clinic.
-- Columns: `clinic` is the Open Dental clinicnum of the transaction; `location_id` is the Hex location_id mapped from the clinic's name (location_name); `prov_type` is OS or Pedo.
-- NOTE: the OS provider list below is keyed on clinicnum + provider.Abbr (3 = Garden Grove, 10 = Cerritos, 11 = Tustin).
-- ===== Parameters ==========================================================
SET @month_end      = DATE_FORMAT(CURDATE(), '%Y-%m-01'); -- exclusive; 1st of the CURRENT month, so the last month included is the previous month
SET @month_start    = DATE_FORMAT(DATE_SUB(@month_end, INTERVAL 1 MONTH), '%Y-01-01'); -- inclusive; January 1 of the year the previous month falls in
SET @clinic_filter  = NULL;         -- NULL = all clinics, otherwise a clinicnum (the transaction's clinic)

-- Production report at the office level. Same columns as Hex's "PROD - Office Balances" (clinic and location_id added).
SELECT
    DATE_FORMAT(t.rpt_date, '%Y-%m') AS tran_month,
    t.clinicnum AS clinic,
    -- clinicnum -> Hex location_id (non-ortho Lollipop locations). Unmapped clinics (e.g. 0 = no clinic) show NULL.
    -- clinic.description (location_name) -> Hex location_id. Unmapped names (e.g. no clinic) show NULL.
    -- The *_ortho locations are a different PMS and are not in Open Dental.
    (CASE LOWER(TRIM(MAX(c.description)))
        WHEN 'placentia'    THEN 'lollipop_placentia'
        WHEN 'garden grove' THEN 'lollipop_garden_grove'
        WHEN 'costa mesa'   THEN 'lollipop_costa_mesa'
        WHEN 'cerritos'     THEN 'lollipop_cerritos'
        WHEN 'tustin'       THEN 'lollipop_tustin'
        WHEN 'long beach'   THEN 'lollipop_long_beach'
        WHEN 'lake forest'  THEN 'lollipop_lake_forest'
        ELSE NULL
    END) AS location_id,
    t.prov_type,
    MAX(c.description) AS location_name,
    ROUND(SUM(CASE WHEN t.tran_type = 'proc' THEN t.amount ELSE 0 END), 2) AS prod,

    ROUND(SUM(CASE WHEN t.tran_type LIKE 'ucr_writeoff%' THEN t.amount ELSE 0 END), 2) AS ucr_writeoff,
    ROUND(SUM(CASE WHEN t.tran_type = 'ins_adj' THEN t.amount ELSE 0 END), 2) AS ins_adj,
    ROUND(SUM(CASE WHEN t.tran_type = 'discount_adj' THEN t.amount ELSE 0 END), 2) AS discount_adj,
    ROUND(SUM(CASE WHEN t.tran_type = 'bd_adj' THEN t.amount ELSE 0 END), 2) AS bd_adj,
    ROUND(SUM(CASE WHEN t.tran_type = 'payplan_adj' THEN t.amount ELSE 0 END), 2) AS payplan_adj,
    ROUND(SUM(CASE WHEN t.tran_type = 'patrefund_prod_adj' THEN t.amount ELSE 0 END), 2) AS patrefund_prod_adj,
    ROUND(SUM(CASE WHEN t.tran_type = 'insrefund_prod_adj' THEN t.amount ELSE 0 END), 2) AS insrefund_prod_adj,
    ROUND(SUM(CASE WHEN t.tran_type = 'unknown_adj' THEN t.amount ELSE 0 END), 2) AS unknown_adj,

    ROUND(SUM(CASE WHEN t.category = 'prod' THEN t.amount ELSE 0 END), 2) AS net_prod,

    ROUND(SUM(CASE WHEN t.tran_type = 'patrefund_coll_adj' THEN t.amount ELSE 0 END), 2) AS patrefund_coll_adj,
    ROUND(SUM(CASE WHEN t.tran_type = 'insrefund_coll_adj' THEN t.amount ELSE 0 END), 2) AS insrefund_coll_adj,

    ROUND(SUM(CASE WHEN t.tran_type = 'ins_pay' THEN t.amount ELSE 0 END), 2) AS ins_pay,
    ROUND(SUM(CASE WHEN t.tran_type = 'pat_pay' THEN t.amount ELSE 0 END), 2) AS pat_pay,

    ROUND(SUM(CASE WHEN t.category = 'coll' THEN t.amount ELSE 0 END), 2) AS net_coll,

    ROUND(SUM(t.amount), 2) AS change_in_bal
FROM (
    SELECT
        l.*,
        l.tran_clinic AS clinicnum,
        l.eff_date AS rpt_date,
        l.base_type AS tran_type,
        (CASE WHEN l.base_type IN ('ins_pay', 'pat_pay', 'insrefund_coll_adj', 'patrefund_coll_adj') THEN 'coll' ELSE 'prod' END) AS category,
        -- OS providers per Hex's provider mapping: (location, provider code). Anyone else is Pedo.
        (CASE WHEN CONCAT(l.tran_clinic, '|', REPLACE(UPPER(pr.abbr), ' ', '')) IN (
                '10|JN-TU',  -- Cerritos, Justin Nguyen
                '3|JN-TU',   -- Garden Grove, Justin Nguyen
                '11|JN-TU',  -- Tustin, Justin Nguyen
                '11|AC-TU',  -- Tustin, Ameet Chopra
                '11|RD-TU'   -- Tustin, Donald Dickinson III
            ) THEN 'OS' ELSE 'Pedo' END) AS prov_type
    FROM (
            -- Completed procedures (production at the office fee)
            SELECT
                'procedurelog' AS tran_source,
                pl.procnum AS tran_id,
                pl.patnum,
                pl.procnum AS proc_num,
                pl.clinicnum AS tran_clinic,
                pl.provnum AS tran_prov,
                NULL AS custom_type,
                pl.procdate AS proc_date,
                pl.procdate AS tran_date,
                pl.procdate AS eff_date,
                pl.dateentryc AS entry_date,
                'proc' AS base_type,
                ROUND(pl.procfee * (pl.unitqty + pl.baseunits), 2) AS amount
            FROM procedurelog pl
            WHERE pl.procstatus = 2 -- complete
                AND pl.procfee != 0
                AND pl.procdate >= @month_start AND pl.procdate < @month_end
            UNION ALL
            -- Insurance write-offs. Booked on the DATE OF SERVICE (like Hex), whether the claim has been paid yet or not.
            -- Status 0 (not received) is the estimated write-off (ucr_writeoff_est), everything else is the actual one.
            SELECT
                'claimproc_wo' AS tran_source,
                cp.claimprocnum AS tran_id,
                cp.patnum,
                cp.procnum AS proc_num,
                cp.clinicnum AS tran_clinic,
                cp.provnum AS tran_prov,
                NULL AS custom_type,
                cp.procdate AS proc_date,
                cp.datecp AS tran_date,
                cp.procdate AS eff_date,
                (CASE WHEN cp.procnum = 0 THEN cp.dateentry ELSE pl.dateentryc END) AS entry_date,
                (CASE WHEN cp.status = 0 THEN 'ucr_writeoff_est' ELSE 'ucr_writeoff' END) AS base_type,
                - cp.writeoff AS amount
            FROM claimproc cp
                LEFT JOIN procedurelog pl ON cp.procnum = pl.procnum
            WHERE cp.status IN (0, 1, 4, 5, 7) -- not received, received, supplemental, cap claim, cap complete
                AND (cp.status != 0 OR cp.claimnum != 0) -- a not-received row only counts once it is on a claim
                AND (cp.procnum = 0 OR pl.procstatus = 2) -- payments by total, or the procedure is complete
                AND cp.writeoff != 0
                AND cp.procdate >= @month_start AND cp.procdate < @month_end
            UNION ALL
            -- Insurance payments, booked on the payment date. Negative payments (takebacks) are insurance refunds.
            SELECT
                'claimproc_pay' AS tran_source,
                cp.claimprocnum AS tran_id,
                cp.patnum,
                cp.procnum AS proc_num,
                cp.clinicnum AS tran_clinic,
                cp.provnum AS tran_prov,
                NULL AS custom_type,
                cp.procdate AS proc_date,
                cp.datecp AS tran_date,
                cp.datecp AS eff_date,
                cp.dateentry AS entry_date,
                (CASE WHEN cp.inspayamt > 0 THEN 'ins_pay' ELSE 'insrefund_coll_adj' END) AS base_type,
                - cp.inspayamt AS amount
            FROM claimproc cp
                LEFT JOIN procedurelog pl ON cp.procnum = pl.procnum
            WHERE cp.status IN (1, 4, 5, 7) -- received, supplemental, cap claim, cap complete
                AND (cp.procnum = 0 OR pl.procstatus = 2)
                AND cp.inspayamt != 0
                AND cp.datecp >= @month_start AND cp.datecp < @month_end
            UNION ALL
            -- Adjustments, classified by the adjustment type's name (see adjustment_types.sql to review the mapping)
            SELECT
                'adjustment' AS tran_source,
                a.adjnum AS tran_id,
                a.patnum,
                a.procnum AS proc_num,
                a.clinicnum AS tran_clinic,
                a.provnum AS tran_prov,
                d.itemname AS custom_type,
                a.procdate AS proc_date,
                a.adjdate AS tran_date,
                a.adjdate AS eff_date,
                a.dateentry AS entry_date,
                CASE
                    WHEN LOWER(d.itemname) LIKE '%disc%' THEN 'discount_adj'
                    WHEN LOWER(d.itemname) LIKE '%bad debt%' OR LOWER(d.itemname) LIKE '%baddebt%' THEN 'bd_adj'
                    WHEN LOWER(d.itemname) LIKE '%refund%' AND LOWER(d.itemname) LIKE '%ins%' THEN 'insrefund_prod_adj'
                    WHEN LOWER(d.itemname) LIKE '%refund%' THEN 'patrefund_prod_adj'
                    WHEN LOWER(d.itemname) LIKE '%contract%' OR LOWER(d.itemname) LIKE '%ppo%' THEN 'ins_adj'
                    WHEN LOWER(d.itemname) LIKE '%pay%plan%' OR LOWER(d.itemname) LIKE '%finance%' THEN 'payplan_adj'
                    ELSE 'unknown_adj'
                END AS base_type,
                a.adjamt AS amount
            FROM adjustment a
                LEFT JOIN definition d ON a.adjtype = d.defnum
            WHERE a.adjamt != 0
                AND a.adjdate >= @month_start AND a.adjdate < @month_end
            UNION ALL
            -- Patient payments (one row per split). Negative splits are patient refunds.
            SELECT
                'paysplit' AS tran_source,
                ps.splitnum AS tran_id,
                ps.patnum,
                ps.procnum AS proc_num,
                ps.clinicnum AS tran_clinic,
                ps.provnum AS tran_prov,
                NULL AS custom_type,
                ps.procdate AS proc_date,
                ps.datepay AS tran_date,
                ps.datepay AS eff_date,
                ps.dateentry AS entry_date,
                (CASE WHEN ps.splitamt > 0 THEN 'pat_pay' ELSE 'patrefund_coll_adj' END) AS base_type,
                - ps.splitamt AS amount
            FROM paysplit ps
            WHERE ps.splitamt != 0
                AND ps.datepay >= @month_start AND ps.datepay < @month_end
    ) l
    LEFT JOIN provider pr ON pr.provnum = l.tran_prov
) t
    LEFT JOIN clinic c ON c.clinicnum = t.clinicnum
WHERE t.rpt_date >= @month_start
    AND t.rpt_date < @month_end
    AND (@clinic_filter IS NULL OR t.clinicnum = @clinic_filter)
GROUP BY
    DATE_FORMAT(t.rpt_date, '%Y-%m'),
    t.clinicnum,
    t.prov_type
ORDER BY t.clinicnum, tran_month, t.prov_type;
