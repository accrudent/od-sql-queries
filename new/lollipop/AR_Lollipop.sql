-- Machine: Lollipop Dental (Open Dental with clinics)
-- AR as of the 1st of the current month (end of last month), one row per location.
-- LOCATION BASIS: like Hex, every transaction and insurance estimate counts toward the clinic where it happened (the ClinicNum on the procedure,
--   claim payment, adjustment, payment split or claim row itself), NOT the guarantor's / patient's clinic. Balances are netted per guarantor
--   AND location, so a family can owe at one office and hold a credit at another.
-- Columns: `clinic` is the Open Dental clinicnum; `location_id` is the Hex location_id mapped from the clinic's name (location_name).
-- The *_ortho locations are a different PMS and are not in Open Dental.
-- ===== Parameters ==========================================================
SET @query_date    = DATE_FORMAT(CURDATE(), '%Y-%m-01'); -- AR as of the 1st of the current month (so, end of last month); the date itself is NOT included
SET @clinic_filter = NULL;         -- NULL = all clinics, otherwise a clinicnum (the transaction's clinic)

-- AR at the office level as of @query_date. Same columns as the Hex "AR - Office Aging" cell
-- (which is what lands in `clinical.AR`). This is the guarantor-level query rolled up by clinic.
SELECT
    pa.ar_date,
    pa.location_id AS clinic,
    -- clinic.description (location_name) -> Hex location_id. Unmapped names (e.g. no clinic) show NULL.
    (CASE LOWER(TRIM(c.description))
        WHEN 'placentia'    THEN 'lollipop_placentia'
        WHEN 'garden grove' THEN 'lollipop_garden_grove'
        WHEN 'costa mesa'   THEN 'lollipop_costa_mesa'
        WHEN 'cerritos'     THEN 'lollipop_cerritos'
        WHEN 'tustin'       THEN 'lollipop_tustin'
        WHEN 'long beach'   THEN 'lollipop_long_beach'
        WHEN 'lake forest'  THEN 'lollipop_lake_forest'
        ELSE NULL
    END) AS location_id,
    c.description AS location_name,
    ROUND(SUM(pa.ins_over_120), 2) AS ins_over_120,
    ROUND(SUM(pa.ins_91_120), 2) AS ins_91_120,
    ROUND(SUM(pa.ins_61_90), 2) AS ins_61_90,
    ROUND(SUM(pa.ins_31_60), 2) AS ins_31_60,
    ROUND(SUM(pa.ins_0_30), 2) AS ins_0_30,
    ROUND(SUM(pa.pat_over_120), 2) AS pat_over_120,
    ROUND(SUM(pa.pat_91_120), 2) AS pat_91_120,
    ROUND(SUM(pa.pat_61_90), 2) AS pat_61_90,
    ROUND(SUM(pa.pat_31_60), 2) AS pat_31_60,
    ROUND(SUM(pa.pat_0_30), 2) AS pat_0_30,
    ROUND(SUM(CASE WHEN pa.balance > 0 THEN pa.balance ELSE 0 END), 2) AS ar_no_ins,
    ROUND(SUM(CASE WHEN pa.balance < 0 THEN pa.balance ELSE 0 END), 2) AS ur_no_ins,
    -ROUND(SUM(pa.ins_est), 2) AS ins_est,
    ROUND(SUM(CASE WHEN pa.pat_resp > 0 THEN pa.pat_resp ELSE 0 END), 2) AS pat_resp,
    ROUND(SUM(CASE WHEN pa.pat_resp < 0 THEN pa.pat_resp ELSE 0 END), 2) AS ur_with_ins
FROM (
    SELECT
        @query_date AS ar_date,
        ab.location_id,
        ab.guar_id AS od_id,
        ab.guar_id,
        g.fname AS given_name,
        g.lname AS family_name,
        -ab.ins_over_120 AS ins_over_120,
        -ab.ins_91_120 AS ins_91_120,
        -ab.ins_61_90 AS ins_61_90,
        -ab.ins_31_60 AS ins_31_60,
        -ab.ins_0_30 AS ins_0_30,
        -- Credits (patient overpayments + insurance estimates) are applied to the oldest patient bucket first until they run out.
        (CASE
            WHEN ab.pat_over_120 > -ab.unapplied_credits THEN ab.pat_over_120 + ab.unapplied_credits
            ELSE 0
        END) AS pat_over_120,
        (CASE
            WHEN ab.pat_over_120 >= -ab.unapplied_credits THEN ab.pat_91_120
            WHEN ab.pat_over_120 + ab.pat_91_120 > -ab.unapplied_credits THEN ab.pat_over_120 + ab.pat_91_120 + ab.unapplied_credits
            ELSE 0
        END) AS pat_91_120,
        (CASE
            WHEN ab.pat_over_120 + ab.pat_91_120 >= -ab.unapplied_credits THEN ab.pat_61_90
            WHEN ab.pat_over_120 + ab.pat_91_120 + ab.pat_61_90 > -ab.unapplied_credits THEN ab.pat_over_120 + ab.pat_91_120 + ab.pat_61_90 + ab.unapplied_credits
            ELSE 0
        END) AS pat_61_90,
        (CASE
            WHEN ab.pat_over_120 + ab.pat_91_120 + ab.pat_61_90 >= -ab.unapplied_credits THEN ab.pat_31_60
            WHEN ab.pat_over_120 + ab.pat_91_120 + ab.pat_61_90 + ab.pat_31_60 > -ab.unapplied_credits THEN ab.pat_over_120 + ab.pat_91_120 + ab.pat_61_90 + ab.pat_31_60 + ab.unapplied_credits
            ELSE 0
        END) AS pat_31_60,
        (CASE
            WHEN ab.pat_over_120 + ab.pat_91_120 + ab.pat_61_90 + ab.pat_31_60 >= -ab.unapplied_credits THEN ab.pat_0_30
            WHEN ab.pat_over_120 + ab.pat_91_120 + ab.pat_61_90 + ab.pat_31_60 + ab.pat_0_30 > -ab.unapplied_credits THEN ab.pat_over_120 + ab.pat_91_120 + ab.pat_61_90 + ab.pat_31_60 + ab.pat_0_30 + ab.unapplied_credits
            ELSE 0
        END) AS pat_0_30,
        ROUND(CASE
            WHEN ab.balance < 0 THEN ab.unapplied_credits + ab.pat_over_120 + ab.pat_91_120 + ab.pat_61_90 + ab.pat_31_60 + ab.pat_0_30
            ELSE 0
        END, 2) AS outstanding_credits,
        ab.balance,
        ab.ins_est, -- negative: insurance still owes us this much
        ab.pat_resp -- balance after insurance estimates
    FROM (
        -- One row per guarantor, summing the per-date rows into aging buckets
        SELECT
            gd.guar_id,
            gd.location_id,
            ROUND(SUM(CASE WHEN gd.aging = '120+'   THEN gd.ins_est ELSE 0 END), 2) AS ins_over_120,
            ROUND(SUM(CASE WHEN gd.aging = '91-120' THEN gd.ins_est ELSE 0 END), 2) AS ins_91_120,
            ROUND(SUM(CASE WHEN gd.aging = '61-90'  THEN gd.ins_est ELSE 0 END), 2) AS ins_61_90,
            ROUND(SUM(CASE WHEN gd.aging = '31-60'  THEN gd.ins_est ELSE 0 END), 2) AS ins_31_60,
            ROUND(SUM(CASE WHEN gd.aging = '0-30'   THEN gd.ins_est ELSE 0 END), 2) AS ins_0_30,
            ROUND(SUM(CASE WHEN gd.balance > 0 AND gd.aging = '120+'   THEN gd.balance ELSE 0 END), 2) AS pat_over_120,
            ROUND(SUM(CASE WHEN gd.balance > 0 AND gd.aging = '91-120' THEN gd.balance ELSE 0 END), 2) AS pat_91_120,
            ROUND(SUM(CASE WHEN gd.balance > 0 AND gd.aging = '61-90'  THEN gd.balance ELSE 0 END), 2) AS pat_61_90,
            ROUND(SUM(CASE WHEN gd.balance > 0 AND gd.aging = '31-60'  THEN gd.balance ELSE 0 END), 2) AS pat_31_60,
            ROUND(SUM(CASE WHEN gd.balance > 0 AND gd.aging = '0-30'   THEN gd.balance ELSE 0 END), 2) AS pat_0_30,
            ROUND(SUM(gd.balance), 2) AS balance,
            ROUND(SUM(gd.ins_est), 2) AS ins_est,
            ROUND(SUM(gd.balance + gd.ins_est), 2) AS pat_resp,
            ROUND(SUM((CASE WHEN gd.balance < 0 THEN gd.balance ELSE 0 END) + gd.ins_est), 2) AS unapplied_credits
        FROM (
            -- One row per guarantor + clinic + effective date, with its age bucket
            SELECT
                x.guar_id,
                x.location_id,
                x.eff_date,
                SUM(x.amount) AS balance,
                SUM(x.ins_est) AS ins_est,
                (CASE
                    WHEN x.eff_date < DATE_SUB(@query_date, INTERVAL 120 DAY) THEN '120+'
                    WHEN x.eff_date < DATE_SUB(@query_date, INTERVAL 90 DAY) THEN '91-120'
                    WHEN x.eff_date < DATE_SUB(@query_date, INTERVAL 60 DAY) THEN '61-90'
                    WHEN x.eff_date < DATE_SUB(@query_date, INTERVAL 30 DAY) THEN '31-60'
                    ELSE '0-30'
                END) AS aging
            FROM (
                SELECT
                    COALESCE(p.guarantor, u.patnum) AS guar_id,
                    u.location_id,
                    u.eff_date,
                    u.amount,
                    u.ins_est
                FROM (
                    SELECT l.patnum, l.tran_clinic AS location_id, l.eff_date, l.amount, 0 AS ins_est
                    FROM (
                        -- Completed procedures (production at the office fee)
                        SELECT
                            'procedurelog' AS tran_source,
                            pl.procnum AS tran_id,
                            pl.patnum,
                            pl.procnum AS proc_num,
                            pl.clinicnum AS tran_clinic,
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
                            AND pl.procdate < @query_date
                        UNION ALL
                        -- Insurance write-offs. Booked on the DATE OF SERVICE (like Hex), whether the claim has been paid yet or not.
                        -- Status 0 (not received) is the estimated write-off (ucr_writeoff_est), everything else is the actual one.
                        SELECT
                            'claimproc_wo' AS tran_source,
                            cp.claimprocnum AS tran_id,
                            cp.patnum,
                            cp.procnum AS proc_num,
                            cp.clinicnum AS tran_clinic,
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
                            AND cp.procdate < @query_date
                        UNION ALL
                        -- Insurance payments, booked on the payment date. Negative payments (takebacks) are insurance refunds.
                        SELECT
                            'claimproc_pay' AS tran_source,
                            cp.claimprocnum AS tran_id,
                            cp.patnum,
                            cp.procnum AS proc_num,
                            cp.clinicnum AS tran_clinic,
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
                            AND cp.datecp < @query_date
                        UNION ALL
                        -- Adjustments, classified by the adjustment type's name (see adjustment_types.sql to review the mapping)
                        SELECT
                            'adjustment' AS tran_source,
                            a.adjnum AS tran_id,
                            a.patnum,
                            a.procnum AS proc_num,
                            a.clinicnum AS tran_clinic,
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
                            AND a.adjdate < @query_date
                        UNION ALL
                        -- Patient payments (one row per split). Negative splits are patient refunds.
                        SELECT
                            'paysplit' AS tran_source,
                            ps.splitnum AS tran_id,
                            ps.patnum,
                            ps.procnum AS proc_num,
                            ps.clinicnum AS tran_clinic,
                            NULL AS custom_type,
                            ps.procdate AS proc_date,
                            ps.datepay AS tran_date,
                            ps.datepay AS eff_date,
                            ps.dateentry AS entry_date,
                            (CASE WHEN ps.splitamt > 0 THEN 'pat_pay' ELSE 'patrefund_coll_adj' END) AS base_type,
                            - ps.splitamt AS amount
                        FROM paysplit ps
                        WHERE ps.splitamt != 0
                            AND ps.datepay < @query_date
                    ) l
                    UNION ALL
                    -- Insurance estimates still outstanding as of the query date (what insurance is expected to pay us).
                    -- Either the claim is not received yet (status 0) or it was received on/after the query date (use what it ended up paying).
                    SELECT
                        cp.patnum,
                        cp.clinicnum AS location_id,
                        cp.procdate AS eff_date,
                        0 AS amount,
                        - (CASE WHEN cp.status = 0 THEN cp.inspayest ELSE cp.inspayamt END) AS ins_est
                    FROM claimproc cp
                        LEFT JOIN procedurelog pl ON cp.procnum = pl.procnum
                    WHERE cp.procdate < @query_date
                        AND (cp.procnum = 0 OR pl.procstatus = 2)
                        AND (
                            (cp.status = 0 AND cp.claimnum != 0)
                            OR (cp.status IN (1, 4, 5, 7) AND cp.datecp >= @query_date)
                        )
                        AND (CASE WHEN cp.status = 0 THEN cp.inspayest ELSE cp.inspayamt END) != 0
                ) u
                    LEFT JOIN patient p ON u.patnum = p.patnum
                WHERE (@clinic_filter IS NULL OR u.location_id = @clinic_filter)
            ) x
            GROUP BY x.guar_id, x.location_id, x.eff_date
        ) gd
        GROUP BY gd.guar_id, gd.location_id
    ) ab
        LEFT JOIN patient g ON g.patnum = ab.guar_id
    WHERE ab.balance != 0
) pa
    LEFT JOIN clinic c ON c.clinicnum = pa.location_id
GROUP BY pa.ar_date, pa.location_id, c.description
ORDER BY pa.location_id;
