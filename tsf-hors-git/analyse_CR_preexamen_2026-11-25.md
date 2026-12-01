# Analysis of the CNDA pre-exam report (25/11/2026)

Result: **not passed**. 9 of 24 passing cases OK, 15 KO. NP 01 KO. Paper 606b KO for 15, 16, 19, 22, 23.
The CNDA asks for a new pre-exam request that redelivers **only the tests listed KO or missing**.

Sources used: the CR, `Cahier_des_charges_consolide_B2_Taxi_editeurs_logiciels.md` (CDC), Annexe 30 (xlsx), the case library
(`cnda_case_library`), the B2 files actually deposited, and the current generator (`app.trip_pricing`, `app.trip_time_context`, `b2_flow`).

Confidence: **confirmed** = reproduced from our own data and a written rule; **probable** = fits the pattern, not proven;
**open** = needs the CNDA or the cahier.

## A. Causes identified

### A1. T1 positions 11-16 (every case) — confirmed
We write `000` in positions 11-13; the Annexe 30 samples leave 11-16 blank. Fix in `b2_flow` (type 1). One line, affects all flows.

### A2. Wrong forfait code (FX1 instead of FX2) — probable, strong
The CDC (4.1) says FX2 depends on departure and/or arrival in the "grandes villes" list. The CNDA flagged `T4A 74-78` for
cases 2, 3, 4, 14, 16, 17, 18, 19, 20, 21, 22. Every one of them has **Grenoble (38185) or Lyon (69123)** as origin or destination
(12 cases involve Grenoble/Lyon, 11 are flagged). The one not flagged is case 11 (Grenoble -> Lyon, FX1 in our flow); the CDC plan
(C11) says "forfait grande ville", so it is probably an omission in the CR, not a valid flow.
NP 01 supports this: its second trip is Grenoble -> Bourgoin, and the CNDA says the case checks that **FX1 and FX2 cannot be mixed**
in one invoice. That only works if Grenoble gives FX2 and Bourgoin -> Valence gives FX1.
Today `grande_ville_eligible` is a flag in the case library (true only for case 23). It must come from a commune list
(Grenoble, Lyon, plus the other "grandes villes", 92/93/94, eligible establishments). The Annexe 30 list holds only 4 communes (Lyon eligible);
the full list is **open**: ask the CNDA or take it from the national convention.
Changing FX1 to FX2 also changes the forfait amounts (13 -> 28 EUR, with abattement) and therefore AMO/AMC and totals.

### A3. KXN unit price wrong when there is an empty return — confirmed
Every case with `empty_leg_hospitalisation = true` is flagged KXN: 4, 9, 11, 13, 14, 15 (trip 3), 16 (trips 4-5), 18, 19.
No case without it is flagged (3, 5, 6, 7, 8, 10, 12 are OK, including case 12 with a solo threshold and case 8 at night).
Our engine multiplies the km amount by the coefficient (0.25 or 0.5): `v_km := round(v_km * v_empty_coef)`, which **halves or quarters** the price.
The CDC (4.2) says: tarif km applied = tarif_base x (100 % + coefficient) / 100, i.e. **x 1.25 below the 50 km threshold, x 1.5 from it**
(Annexe C table: 25 % / 50 %). Case 4 shows 39,04 EUR (x 0.5) where the rule gives 117,12 EUR (x 1.5 on 64 km at 1,22 EUR).
Open detail: the exact rounding sequence (rate rounded to the cent before multiplying by km, CDC 4.2 and 4.3).
Case 20 is also flagged KXN without an empty return: it comes from the HTP structure (A5).

### A4. TMR unit price (case 15) — confirmed
CDC 6.4/6.5: for TMR the unit price is the **TPMR tariff** and the quantity is the number of TPMR trips. Our lot 140 has `TMR qty 03, PU 0009000`
(PU = base). It must be `PU 0003000`, base 9000. For single-trip cases the two coincide, which is why only case 15 fails.

### A5. Night vs Sunday/holiday classification (case 22, paper and traceurs) — confirmed
`app.trip_time_context` tests Sunday / Saturday from 12:00 / holiday **before** testing the night majority. The CDC (4.3) says the
Sunday/holiday majoration applies to a *daytime* trip, and Saturday after 20:00 / Sunday before 08:00 are **Nuit** when the majority of the
time is in the night range (this is exactly Annexe case C17). Case 22 trips: Sat 19:00-20:07 -> F; Sat 19:50-20:57 -> **N**; Sun 07:00-08:07 -> **N**;
Sun 07:50-08:57 -> F. We sent `NXF qty 4` and no `NXN`: that is the CR's "NXF quantity wrong" and "an acte traceur is missing", and the paper
error "trips 2 and 3 should be night". Fix: compute the night majority first, then the weekend/holiday rule.

### A6. HTP flows (cases 17-20) were never regenerated — confirmed for 17 and 18
Lots 070-073 were sent on 16/10 with an older generator. The CR lists what the current generator already does differently:
T2 complement `A`, sequence `00`, code lieu `1`, 4T all zero, 4U positions 118/125 blank, TPR/NXN/RX1 unit price `0000002`.
A fresh generation of 17 and 18 with the current code gives these values. What is **still wrong** in the HTP flows: the rate is **065** (Annexe TP CONTRE TP shows 055,
and the library only had its 0601 fix for the other cases), plus A2 (FX2) and A3 (vide).
So 17-20 need: coverage_rate 55, FX2, vide fix, then a new lot.

### A7. Case 21 — open
The CR flags sequence, act code, rate and code lieu for case 21. Our deposited lot 155 already has sequence 00, lieu 1 and rate 055.
Either the CNDA read another lot (an old one), or it expects another structure (the plan marks 17-21 "TP TP"). Ask the CNDA which lot and
which expected record. The act code is explained by A2.

### A8. NP 01 — confirmed
The CNDA expects a blocking control `FORFAIT-001`: one invoice cannot hold both FX1 and FX2 (here Bourgoin -> Valence and Grenoble -> Bourgoin).
Our current control checks something else. Needs the new control (backend, blocking message) and two new screenshots (entry and refusal).
Depends on A2 (the second trip must be FX2).

### A9. Paper 606b — to do
General remarks (all five papers): same margins and font sizes as the official 606b-09/2025 model, no added boxes, payment centre number filled,
detail of local supplements shown (it is missing), larger font in the annex "renseignements concernant les trajets".
Case 15: more than two trips -> tick the box and fill only the annex; local supplement shown in euros.
Case 16: "dispense d'avance des frais" wrong (our paper says "Totale"; the CDC 10.3 ties it to the payee 15/05/00; probably "partielle" for AMO only) — **open**.
Case 22: trips 2 and 3 "nuit" (A5).
The renderer is `TSF/Core/B2FormRenderer.swift` / `B2FormFields.swift`. Every paper must be regenerated after the B2 fixes, because forfait codes and amounts change.

## B. What stays valid
Cases 1, 5, 6, 7, 8, 10, 12, 15 Bis, 23, NP 02, NP 03, Tech 1 and the data-securing evidence are OK. Do not resend them.
Fix A1 (T1 11-16) changes every file, but the CNDA asks only for the tests in error.
Cases 15 Bis and 23 are listed OK with general remarks only (A1, paper for 23).

## C. Plan
1. Generator: A1, A2 (commune list), A3, A4, A5, A6 (rates 17-20). One migration + tests.
2. Recompute and verify against the CDC and Annexe 30 formulas, case by case (15 KO flows).
3. NP 01: new control, new screenshots.
4. Paper 606b: renderer fixes, regenerate 15, 16, 19, 22, 23.
5. New lots for the KO cases only, send one by one (RSP for each), rebuild the package, new pre-exam request.
6. Questions for the CNDA: grandes villes list (A2), case 21 (A7), dispense d'avance case 16 (A9).
