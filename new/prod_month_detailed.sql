-- ===== Parameters ==========================================================
SET @month_start    = '2026-02-01'; -- inclusive; the month being reported
SET @month_end      = '2026-03-01'; -- exclusive; first day of the NEXT month
SET @clinic_filter  = NULL;         -- NULL = all clinics, otherwise a clinicnum (the guarantor's clinic)
SET @book_backdated = 1;            -- 1 = book backdated entries as ppa_* in the month they were entered (mirrors Hex prior-period adjustments)
SET @ppa_start      = '2025-11-01'; -- entries made before this date are never treated as backdated (conversion / pre-snapshot data)

-- Production report at the guarantor level. Same columns as the Hex `clinical.Production` table.
-- Sign convention: production is positive; write-offs, adjustments, payments and refunds-of-payments follow the ledger sign
-- (reductions are negative), so change_in_bal = how much the family's balance moved in the month.
SELECT
    DATE_FORMAT(t.rpt_date, '%Y-%m') AS tran_month,
    MAX(g.fname) AS given_name,
    MAX(g.lname) AS family_name,
    g.patnum AS od_id,
    g.patnum AS guar_id,
    g.clinicnum AS location_id,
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
    ROUND(SUM(CASE WHEN t.tran_type = 'ppa_prod_adj' THEN t.amount ELSE 0 END), 2) AS ppa_prod_adj,

    ROUND(SUM(CASE WHEN t.category = 'prod' THEN t.amount ELSE 0 END), 2) AS net_prod,

    ROUND(SUM(CASE WHEN t.tran_type = 'patrefund_coll_adj' THEN t.amount ELSE 0 END), 2) AS patrefund_coll_adj,
    ROUND(SUM(CASE WHEN t.tran_type = 'insrefund_coll_adj' THEN t.amount ELSE 0 END), 2) AS insrefund_coll_adj,
    ROUND(SUM(CASE WHEN t.tran_type = 'ppa_coll_adj' THEN t.amount ELSE 0 END), 2) AS ppa_coll_adj,

    ROUND(SUM(CASE WHEN t.tran_type = 'ins_pay' THEN t.amount ELSE 0 END), 2) AS ins_pay,
    ROUND(SUM(CASE WHEN t.tran_type = 'pat_pay' THEN t.amount ELSE 0 END), 2) AS pat_pay,

    ROUND(SUM(CASE WHEN t.category = 'coll' THEN t.amount ELSE 0 END), 2) AS net_coll,

    ROUND(SUM(t.amount), 2) AS change_in_bal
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
GROUP BY
    DATE_FORMAT(t.rpt_date, '%Y-%m'),
    g.patnum,
    g.clinicnum
ORDER BY g.clinicnum, tran_month, g.patnum;
