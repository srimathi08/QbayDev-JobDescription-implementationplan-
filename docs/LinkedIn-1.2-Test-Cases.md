# LinkedIn Fetch 1.2.0 – extra test cases (03-12-2026)

Add these to the LinkedIn Score Check Test Guide (cases 21–26). Before testing: reload the extension in
`chrome://extensions` and check that the popup shows version **1.2.0**.

| # | Test | Steps | Expected |
|---|------|-------|----------|
| 21 | Skills on your own profile | Fetch again on Srimathi (her own LinkedIn) | LinkedIn Skills shows every skill (9), not only "HTML" |
| 22 | Certifications | Fetch a candidate who has Licenses & certifications on LinkedIn | LinkedIn Certifications lists each one: name, issuer, issued date |
| 23 | More than 2–3 certifications | Fetch a candidate whose LinkedIn shows "Show all N licenses & certifications" | Card shows "Reading certifications…"; the field lists all N |
| 24 | Projects | Fetch a candidate with Projects on LinkedIn | LinkedIn Projects lists each project: name, dates, skills, description |
| 25 | Real years of experience | Fetch Srimathi | Match tile / scores treat her as about 1.6 years (May 2022 – Nov 2023), not 4 |
| 26 | Certification points | Candidate with a certificate that the job's Skills / Qualifications mention (e.g. "Salesforce Administrator") | Verdict reasons and LinkedIn score improve; the 10 certification points now count |

Also check on the candidate page: the new **LinkedIn Profile (from Fetch LinkedIn)** section shows Headline,
Location, About, Skills, Experience (with role descriptions), Education, Certifications and Projects.

Good to know
- A candidate with no certifications or projects on LinkedIn keeps the same scores when fetched again
  (nothing new to score).
- A candidate whose LinkedIn has certifications or projects is re-scored once on the next fetch.
- If a certificate or project is missing or split wrongly, send the admin a screenshot of that LinkedIn
  section: LinkedIn's page layout may differ from what the extension expects.
