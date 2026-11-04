-- Review how every adjustment type in Open Dental is being mapped to a Hex-style transaction type.
-- Anything landing in unknown_adj that shouldn't be: add its name to the CASE in the ledger (it matches on lowercased itemname).
SELECT
    a.adjtype AS defnum,
    d.itemname AS adjustment_type,
    d.itemvalue AS sign_flag,
    CASE
        WHEN LOWER(d.itemname) LIKE '%disc%' THEN 'discount_adj'
        WHEN LOWER(d.itemname) LIKE '%bad debt%' OR LOWER(d.itemname) LIKE '%baddebt%' THEN 'bd_adj'
        WHEN LOWER(d.itemname) LIKE '%refund%' AND LOWER(d.itemname) LIKE '%ins%' THEN 'insrefund_prod_adj'
        WHEN LOWER(d.itemname) LIKE '%refund%' THEN 'patrefund_prod_adj'
        WHEN LOWER(d.itemname) LIKE '%contract%' OR LOWER(d.itemname) LIKE '%ppo%' THEN 'ins_adj'
        WHEN LOWER(d.itemname) LIKE '%pay%plan%' OR LOWER(d.itemname) LIKE '%finance%' THEN 'payplan_adj'
        ELSE 'unknown_adj'
    END AS tran_type,
    COUNT(*) AS quantity,
    ROUND(SUM(a.adjamt), 2) AS total_amount,
    MIN(a.adjdate) AS first_used,
    MAX(a.adjdate) AS last_used
FROM adjustment a
    LEFT JOIN definition d ON a.adjtype = d.defnum
WHERE a.adjamt != 0
GROUP BY a.adjtype, d.itemname, d.itemvalue
ORDER BY ABS(SUM(a.adjamt)) DESC;
