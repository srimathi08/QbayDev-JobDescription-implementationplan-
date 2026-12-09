# Connect Recruiter permission (System Administrator profile)

09-12-2026 (CM-TC-033). Candidate Matching > Email showed "You do not have the Connect Recruiter permission required to
send two-way candidate emails." The custom permission Connect_Recruiter_Access was granted only through the
Connect Recruiter permission set. This kit enables it on the System Administrator profile (Admin) only.
No permission sets, no Qbay Admin change, no code change.

    sf project deploy start --metadata-dir deploy/connect-recruiter-permission --target-org QbayDevJobdes
