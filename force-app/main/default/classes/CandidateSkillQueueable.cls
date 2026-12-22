/**
 * Creates Skill__c (master) and Employee_Skill__c (candidate <-> skill) records.
 * Only the skills named in the resumes are queried; new skills carry a unique Skill_Key__c,
 * so two uploads running at the same time cannot create the same skill twice.
 */
public class CandidateSkillQueueable implements Queueable {

    private static final Set<String> PROFICIENCIES = new Set<String>{ 'Beginner', 'Intermediate', 'Advanced', 'Expert' };

    private List<Account> accounts;
    private List<List<Map<String, Object>>> skillsByResume;

    // CM-TC-012 (09-12-2026): inside the IntakeProcessor queueable only one more job can be queued, and this skills job
    // takes it, so JobMatchJob could never start after an upload. The caller sets matchAfterSkills before
    // CandidateCreationController.process; this job then starts the reverse matching once the skills are saved.
    public static Boolean matchAfterSkills = false;
    // true once a skills job that will start the matching has been queued in this transaction (the caller then does not)
    public static Boolean matchChained = false;
    @TestVisible static Set<Id> matchRequestedFor;

    public class MatchSkippedException extends Exception {}

    private Boolean matchAfter = false;

    public CandidateSkillQueueable(List<Account> accounts, List<List<Map<String, Object>>> skillsByResume) {
        this(accounts, skillsByResume, false);
    }

    public CandidateSkillQueueable(List<Account> accounts, List<List<Map<String, Object>>> skillsByResume, Boolean matchAfter) {
        this.accounts = accounts;
        this.skillsByResume = skillsByResume;
        this.matchAfter = matchAfter == true || matchAfterSkills == true;
    }

    public Boolean matchesAfter() {
        return matchAfter;
    }

    /** Start reverse matching now (no skills job was queued); logs an Error_Log when no queueable slot is left. */
    public static void startMatchingNow(Set<Id> people, String source) {
        if (people == null || people.isEmpty()) return;
        if (JobMatchJob.enqueueCandidates(people) == null) {
            UtilityClass.createElog(new MatchSkippedException('Matching was not started for ' + people.size()
                + ' candidate(s) (' + source + ', no queueable slot): ' + String.join(new List<Id>(people), ', ')),
                'CandidateSkillQueueable', 'startMatchingNow');
        }
    }

    public void execute(QueueableContext qc) {
        try {
            run();
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateSkillQueueable', 'execute');
        }
        if (matchAfter) startMatching();
    }

    /** Reverse matching for these candidates, now that their skills are saved (same JobMatchJob limits as before). */
    @TestVisible
    private void startMatching() {
        Set<Id> people = new Set<Id>();
        if (accounts != null) for (Account a : accounts) if (a != null && a.Id != null) people.add(a.Id);
        if (people.isEmpty()) return;
        matchRequestedFor = people;
        if (Test.isRunningTest() && System.isQueueable()) return; // tests cannot chain a queueable from a queueable
        if (JobMatchJob.enqueueCandidates(people) == null) {
            UtilityClass.createElog(new MatchSkippedException('Matching was not started for ' + people.size()
                + ' candidate(s) after their skills were saved (no queueable slot): ' + String.join(new List<Id>(people), ', ')),
                'CandidateSkillQueueable', 'startMatching');
        }
    }

    @TestVisible
    private void run() {
        if (accounts == null || accounts.isEmpty() || skillsByResume == null) return;

        // ---------- names and keys used in these resumes ----------
        Map<String, Map<String, Object>> firstByKey = new Map<String, Map<String, Object>>();
        Set<String> rawNames = new Set<String>();
        for (Integer i = 0; i < accounts.size() && i < skillsByResume.size(); i++) {
            if (skillsByResume[i] == null) continue;
            for (Map<String, Object> s : skillsByResume[i]) {
                String raw = AiJson.str(s, 'name');
                String key = clean(raw);
                if (key == '') continue;
                rawNames.add(raw.left(255));
                if (!firstByKey.containsKey(key)) firstByKey.put(key, s);
            }
        }
        if (firstByKey.isEmpty()) return;

        Map<String, Skill__c> skillMaster = loadSkills(firstByKey.keySet(), rawNames);

        // ---------- new master skills ----------
        List<Skill__c> newSkills = new List<Skill__c>();
        for (String key : firstByKey.keySet()) {
            if (skillMaster.containsKey(key)) continue;
            Map<String, Object> s = firstByKey.get(key);
            newSkills.add(new Skill__c(
                Skill_Name__c = AiJson.str(s, 'name').left(255),
                Skill_Key__c = key.left(255),
                Active__c = true,
                Category__c = AiJson.str(s, 'Category')
            ));
        }
        if (!newSkills.isEmpty()) {
            // allOrNone = false: a parallel run may have just inserted the same key
            Database.insert(newSkills, false);
            skillMaster = loadSkills(firstByKey.keySet(), rawNames);
        }

        // ---------- employee skills ----------
        Map<String, Employee_Skill__c> existingMap = new Map<String, Employee_Skill__c>();
        for (Employee_Skill__c es : [
            SELECT Id, Employee_Name__c, Skill__c, Full_Skill_Name__c, Proficiency__c
            FROM Employee_Skill__c WHERE Employee_Name__c IN :accounts
            LIMIT 10000 // Fix 4 (14-12-2026): upper bound (a resume has tens of skills)
        ]) {
            existingMap.put(es.Employee_Name__c + '::' + clean(es.Full_Skill_Name__c), es);
        }

        List<Employee_Skill__c> toInsert = new List<Employee_Skill__c>();
        Map<Id, Employee_Skill__c> toUpdate = new Map<Id, Employee_Skill__c>();
        Set<String> seen = new Set<String>();

        for (Integer i = 0; i < accounts.size() && i < skillsByResume.size(); i++) {
            Account acc = accounts[i];
            if (skillsByResume[i] == null) continue;
            for (Map<String, Object> s : skillsByResume[i]) {
                String raw = AiJson.str(s, 'name');
                String norm = clean(raw);
                if (norm == '') continue;
                String key = acc.Id + '::' + norm;
                if (seen.contains(key)) continue;
                seen.add(key);

                Skill__c skillRef = skillMaster.get(norm);
                if (skillRef == null) continue;
                String proficiency = normalizeProficiency(AiJson.str(s, 'proficiency'));

                if (existingMap.containsKey(key)) {
                    Employee_Skill__c ex = existingMap.get(key);
                    if (proficiency != null && ex.Proficiency__c != proficiency) {
                        ex.Proficiency__c = proficiency;
                        toUpdate.put(ex.Id, ex);
                    }
                } else {
                    toInsert.add(new Employee_Skill__c(
                        Name = raw.left(80),
                        Full_Skill_Name__c = raw,
                        Skill__c = skillRef.Id,
                        Employee_Name__c = acc.Id,
                        Proficiency__c = proficiency
                    ));
                }
            }
        }
        if (!toInsert.isEmpty()) insert toInsert;
        if (!toUpdate.isEmpty()) update toUpdate.values();
    }

    private static Map<String, Skill__c> loadSkills(Set<String> keys, Set<String> rawNames) {
        Map<String, Skill__c> m = new Map<String, Skill__c>();
        for (Skill__c sk : [
            SELECT Id, Skill_Name__c, Skill_Key__c FROM Skill__c
            WHERE Skill_Key__c IN :keys OR Skill_Name__c IN :rawNames
            ORDER BY CreatedDate ASC
            LIMIT 10000 // Fix 4 (14-12-2026): upper bound
        ]) {
            String k = String.isNotBlank(sk.Skill_Key__c) ? sk.Skill_Key__c : clean(sk.Skill_Name__c);
            if (!m.containsKey(k)) m.put(k, sk);
        }
        return m;
    }

    private static String normalizeProficiency(String p) {
        if (p == null) return 'Intermediate';
        for (String v : PROFICIENCIES) {
            if (v.equalsIgnoreCase(p.trim())) return v;
        }
        return 'Intermediate';
    }

    private static String clean(String s) {
        return s == null ? '' : s.toLowerCase().replaceAll('[^a-z0-9]', '');
    }
}