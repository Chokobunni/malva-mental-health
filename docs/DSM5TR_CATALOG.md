# DSM-5-TR diagnosis catalog

The clinician-only diagnosis picker uses the bundled `assets/data/dsm5tr_id_en.json` catalog. It stores the existing `diagnosis_summary` string format so historical records and API DTOs remain compatible. A patient is never assigned a diagnosis by this catalog.

The Indonesian and English labels and chapter index were transcribed from [Sehari's DSM-5-TR index](https://sehari.id/dsm-5-tr). The code system is ICD-10-CM, distinct from a general ICD-10 browser.

The code mappings were checked against the [APA DSM-5-TR coding updates](https://www.psychiatry.org/psychiatrists/practice/dsm/updates-to-dsm/dsm5tr-code-updates) and the [CDC 2026 ICD-10-CM code descriptions](https://ftp.cdc.gov/pub/Health_Statistics/NCHS/Publications/ICD10CM/2026/). APA corrections take precedence. For example, Prolonged Grief Disorder is `F43.81` and Other Specified Trauma- and Stressor-Related Disorder is `F43.89`, superseding Sehari's stale `F43.8` examples.

DSM-5-TR criteria, specifiers, differential diagnosis, and code-first etiology instructions remain in the APA manual and are intentionally not copied into the app. Some DSM entries have no single ICD-10-CM code or require additional etiological codes. These appear only when a current code can be verified and are not a substitute for clinical judgment or coding guidance.

## Referensi klinis

- American Psychiatric Association. (2022). *Diagnostic and Statistical Manual of Mental Disorders* (5th ed., text rev.). [DSM-5-TR](https://doi.org/10.1176/appi.books.9780890425787)
- American Psychiatric Association. (2022). *Desk Reference to the Diagnostic Criteria From DSM-5-TR*. [Desk Reference](https://doi.org/10.1176/appi.books.9780890427828)
- First, M. B. (2024). *DSM-5-TR Handbook of Differential Diagnosis*. [Handbook](https://doi.org/10.1176/appi.books.9781615375363)
