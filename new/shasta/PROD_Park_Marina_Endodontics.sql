-- Machine: Park Marina Endodontics (Open Dental database holds Riverbend A = clinic 1 and Park Marina Endodontics = clinic 4)
-- VARIANT: year-to-date by month, one row per clinic per month, from January 1 through the PREVIOUS month. No prior-period-adjustment (PPA) logic:
-- every transaction is reported in the month it belongs to (eff_date); nothing is re-booked by entry date.
-- Columns: `clinic` is the Open Dental clinicnum (the guarantor's clinic); `location_id` is the mapped Hex location_id.
-- ===== Parameters ==========================================================
SET @month_end      = DATE_FORMAT(CURDATE(), '%Y-%m-01'); -- exclusive; 1st of the CURRENT month, so the last month included is the previous month
SET @month_start    = DATE_FORMAT(DATE_SUB(@month_end, INTERVAL 1 MONTH), '%Y-01-01'); -- inclusive; January 1 of the year the previous month falls in
SET @clinic_filter  = NULL;         -- NULL = all clinics, otherwise a clinicnum (the guarantor's clinic)

-- Production report at the office level. Same columns as Hex's "PROD - Office Balances" (clinic and location_id added).
SELECT
    DATE_FORMAT(t.rpt_date, '%Y-%m') AS tran_month,
    g.clinicnum AS clinic,
    -- clinicnum -> Hex location_id. Add a WHEN line for each clinic of this practice group; unmapped clinics show NULL.
    (CASE g.clinicnum
        WHEN 1 THEN 'shasta_riverbend_family_dental_care_a'
        WHEN 4 THEN 'shasta_park_marina_endodontics'
        ELSE NULL
    END) AS location_id,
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
        l.eff_date AS rpt_date,
        l.base_type AS tran_type,
        (CASE WHEN l.base_type IN ('ins_pay', 'pat_pay', 'insrefund_coll_adj', 'patrefund_coll_adj') THEN 'coll' ELSE 'prod' END) AS category
    FROM (
            -- Completed procedures (production at the office fee)
            SELECT
                'procedurelog' AS tran_source,
                pl.procnum AS tran_id,
                pl.patnum,
                pl.procnum AS proc_num,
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
) t
    LEFT JOIN patient p ON t.patnum = p.patnum
    LEFT JOIN patient g ON g.patnum = COALESCE(p.guarantor, t.patnum)
    LEFT JOIN clinic c ON c.clinicnum = g.clinicnum
WHERE t.rpt_date >= @month_start
    AND t.rpt_date < @month_end
    AND (@clinic_filter IS NULL OR g.clinicnum = @clinic_filter)
GROUP BY
    DATE_FORMAT(t.rpt_date, '%Y-%m'),
    g.clinicnum
ORDER BY g.clinicnum, tran_month;
