-- ===== Parameters ==========================================================
SET @month_start    = '2026-02-01'; -- inclusive; the month being reported
SET @month_end      = '2026-03-01'; -- exclusive; first day of the NEXT month
SET @clinic_filter  = NULL;         -- NULL = all clinics, otherwise a clinicnum (the guarantor's clinic)
SET @book_backdated = 1;            -- 1 = book backdated entries as ppa_* in the month they were entered (mirrors Hex prior-period adjustments)
SET @ppa_start      = '2025-11-01'; -- entries made before this date are never treated as backdated (conversion / pre-snapshot data)

-- The raw ledger, one row per transaction, using the same transaction types as the Hex `ctrans` table.
-- Every other query in this folder is an aggregation of this. Use it to drill into any number on a report.
--   amount > 0 increases what the family owes (production, refunds); amount < 0 reduces it (write-offs, adjustments, payments).
--   eff_date = when the transaction counts (date of service for procedures and write-offs, otherwise the date it happened)
--   rpt_date = the month it is reported in; differs from eff_date only for backdated entries (is_ppa = 1)
SELECT
    t.tran_source,
    t.tran_id,
    g.clinicnum AS location_id,
    g.patnum AS guar_id,
    t.patnum,
    CONCAT(p.fname, ' ', p.lname) AS pat_name,
    t.proc_num,
    t.custom_type,
    t.proc_date,
    t.tran_date,
    t.eff_date,
    t.entry_date,
    t.rpt_date,
    t.is_ppa,
    t.base_type,
    t.tran_type,
    t.category,
    t.amount
FROM (
    SELECT
        b.*,
        (CASE WHEN b.is_ppa = 1 THEN b.entry_date ELSE b.eff_date END) AS rpt_date,
        (CASE
            WHEN b.is_ppa = 1 AND b.base_type IN ('ins_pay', 'pat_pay', 'insrefund_coll_adj', 'patrefund_coll_adj') THEN 'ppa_coll_adj'
            WHEN b.is_ppa = 1 THEN 'ppa_prod_adj'
            ELSE b.base_type
        END) AS tran_type,
        (CASE WHEN b.base_type IN ('ins_pay', 'pat_pay', 'insrefund_coll_adj', 'patrefund_coll_adj') THEN 'coll' ELSE 'prod' END) AS category
    FROM (
        SELECT
            l.*,
            (CASE
                WHEN @book_backdated = 1 AND l.entry_date >= @ppa_start AND l.entry_date > LAST_DAY(l.eff_date) THEN 1
                ELSE 0
            END) AS is_ppa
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
                AND pl.procdate < @month_end AND (pl.procdate >= @month_start OR pl.dateentryc >= @month_start)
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
                AND cp.procdate < @month_end AND (cp.procdate >= @month_start OR (CASE WHEN cp.procnum = 0 THEN cp.dateentry ELSE pl.dateentryc END) >= @month_start)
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
                AND cp.datecp < @month_end AND (cp.datecp >= @month_start OR cp.dateentry >= @month_start)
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
                AND a.adjdate < @month_end AND (a.adjdate >= @month_start OR a.dateentry >= @month_start)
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
                AND ps.datepay < @month_end AND (ps.datepay >= @month_start OR ps.dateentry >= @month_start)
        ) l
    ) b
) t
    LEFT JOIN patient p ON t.patnum = p.patnum
    LEFT JOIN patient g ON g.patnum = COALESCE(p.guarantor, t.patnum)
    LEFT JOIN clinic c ON c.clinicnum = g.clinicnum
WHERE t.rpt_date >= @month_start
    AND t.rpt_date < @month_end
    AND (@clinic_filter IS NULL OR g.clinicnum = @clinic_filter)
ORDER BY g.clinicnum, g.patnum, t.eff_date, t.tran_source, t.tran_id;
