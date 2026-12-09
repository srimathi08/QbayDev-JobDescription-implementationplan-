/**
 * CM-F7: the Overview filter box also searches the org, so a recruiter can find a candidate or an open job
 * by name, client, owner, skills, location or stage - not only the rows already on the screen.
 * Read-only, user mode (sharing and field access apply).
 */
public with sharing class CmSearchController {

    public class Hit {
        @AuraEnabled public Id id;
        @AuraEnabled public String kind;   // job | candidate
        @AuraEnabled public String name;
        @AuraEnabled public String sub;
    }

    public class Results {
        @AuraEnabled public List<Hit> jobs = new List<Hit>();
        @AuraEnabled public List<Hit> candidates = new List<Hit>();
    }

    static final Integer MAX_ROWS = 15;

    @AuraEnabled(cacheable=true)
    public static Results search(String term) {
        try {
            return doSearch(term);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmSearchController', 'search');
            throw aura('The search could not run: ' + e.getMessage().left(200));
        }
    }

    private static Results doSearch(String term) {
        Results out = new Results();
        String t = term == null ? '' : term.trim();
        if (t.length() < 2) return out;
        String likeTerm = '%' + String.escapeSingleQuotes(t) + '%';

        Map<Id, Opportunity> jobs = new Map<Id, Opportunity>([
            SELECT Id, Name, Account.Name, StageName, Owner.Name, Job_Location__c
            FROM Opportunity
            WHERE RecordType.DeveloperName = 'Resourcing' AND IsClosed = false
              AND (Name LIKE :likeTerm OR Account.Name LIKE :likeTerm OR Owner.Name LIKE :likeTerm
                   OR StageName LIKE :likeTerm)
            WITH USER_MODE ORDER BY CreatedDate DESC LIMIT :MAX_ROWS
        ]);
        Map<Id, Account> cands = new Map<Id, Account>([
            SELECT Id, Name, Designation__c, Current_Location__c, Owner.Name
            FROM Account
            WHERE RecordType.DeveloperName = 'Candidates'
              AND (Name LIKE :likeTerm OR Designation__c LIKE :likeTerm OR Current_Location__c LIKE :likeTerm OR Owner.Name LIKE :likeTerm)
            WITH USER_MODE ORDER BY LastModifiedDate DESC LIMIT :MAX_ROWS
        ]);

        // skills and other long text are only reachable through search (SOSL)
        String sosl = t.replaceAll('[?&|!{}\\[\\]()^~*:\\\\"\'+\\-]', ' ').trim();
        if (sosl.length() >= 2 && (jobs.size() < MAX_ROWS || cands.size() < MAX_ROWS)) {
            List<List<SObject>> found = Search.query(
                'FIND \'' + sosl + '*\' IN ALL FIELDS RETURNING '
                + 'Opportunity(Id, Name, Account.Name, StageName, Owner.Name, Job_Location__c WHERE RecordType.DeveloperName = \'Resourcing\' AND IsClosed = false LIMIT ' + MAX_ROWS + '), '
                + 'Account(Id, Name, Designation__c, Current_Location__c, Owner.Name WHERE RecordType.DeveloperName = \'Candidates\' LIMIT ' + MAX_ROWS + ')',
                AccessLevel.USER_MODE);
            for (SObject s : found[0]) if (jobs.size() < MAX_ROWS && !jobs.containsKey(s.Id)) jobs.put(s.Id, (Opportunity) s);
            for (SObject s : found[1]) if (cands.size() < MAX_ROWS && !cands.containsKey(s.Id)) cands.put(s.Id, (Account) s);
        }

        for (Opportunity o : jobs.values()) {
            Hit h = new Hit();
            h.id = o.Id;
            h.kind = 'job';
            h.name = o.Name;
            h.sub = join(new List<String>{ o.Account?.Name, o.StageName, o.Job_Location__c, o.Owner?.Name });
            out.jobs.add(h);
        }
        for (Account a : cands.values()) {
            Hit h = new Hit();
            h.id = a.Id;
            h.kind = 'candidate';
            h.name = a.Name;
            h.sub = join(new List<String>{ a.Designation__c, a.Current_Location__c, a.Owner?.Name });
            out.candidates.add(h);
        }
        return out;
    }

    static String join(List<String> parts) {
        List<String> keep = new List<String>();
        for (String p : parts) if (String.isNotBlank(p)) keep.add(p);
        return String.join(keep, ' · ');
    }

    private static AuraHandledException aura(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}
