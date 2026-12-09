/**
 * CM-F10 / CM-F11 (08-12-2026), read-only.
 *  - jobCounts: open recruiting jobs of the current user and of the team, for the "My jobs (n)" / "Team (n)" switch.
 *  - getSowContext: what Job 360 needs for "Create SOW" - is the job won, who joined or was selected (Resource 1-5),
 *    and the SOWs already made for the job. The SOW object and the SOW_new_Screen flow are not changed; the LWC
 *    opens that flow with these values filled in.
 */
public with sharing class CmSowController {

    public class Counts {
        @AuraEnabled public Integer mine = 0;
        @AuraEnabled public Integer team = 0;
    }

    public class Person {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String status;
        @AuraEnabled public Date joiningDate;
    }

    public class Sow {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String status;
        @AuraEnabled public Date startDate;
        @AuraEnabled public Date endDate;
        @AuraEnabled public Decimal totalValue;
    }

    public class Context {
        @AuraEnabled public Id jobId;
        @AuraEnabled public String jobName;
        @AuraEnabled public Id accountId;
        @AuraEnabled public String stage;
        @AuraEnabled public Boolean won = false;
        @AuraEnabled public Boolean canCreate = false;
        @AuraEnabled public Boolean canRead = false;
        @AuraEnabled public List<Person> people = new List<Person>();
        @AuraEnabled public List<Sow> sows = new List<Sow>();
    }

    static final Set<String> PLACED = new Set<String>{ 'Joined', 'Selected' };

    @AuraEnabled
    public static Counts jobCounts() {
        try {
            return doJobCounts();
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmSowController', 'jobCounts');
            throw aura('The job counts could not be loaded: ' + e.getMessage().left(200));
        }
    }

    private static Counts doJobCounts() {
        Counts c = new Counts();
        Id me = UserInfo.getUserId();
        for (AggregateResult ar : [
            SELECT OwnerId o, COUNT(Id) n FROM Opportunity
            WHERE RecordType.DeveloperName = 'Resourcing' AND IsClosed = false
            WITH USER_MODE GROUP BY OwnerId
        ]) {
            Integer n = (Integer) ar.get('n');
            c.team += n;
            if ((Id) ar.get('o') == me) c.mine += n;
        }
        return c;
    }

    @AuraEnabled
    public static Context getSowContext(Id jobId) {
        try {
            return doGetSowContext(jobId);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmSowController', 'getSowContext');
            throw aura('The SOW details could not be loaded: ' + e.getMessage().left(200));
        }
    }

    private static Context doGetSowContext(Id jobId) {
        Context ctx = new Context();
        if (jobId == null) return ctx;
        List<Opportunity> jobs = [SELECT Id, Name, AccountId, StageName, IsWon FROM Opportunity WHERE Id = :jobId WITH USER_MODE LIMIT 1];
        if (jobs.isEmpty()) return ctx;
        Opportunity o = jobs[0];
        ctx.jobId = o.Id;
        ctx.jobName = o.Name;
        ctx.accountId = o.AccountId;
        ctx.stage = o.StageName;
        ctx.won = o.IsWon == true;

        for (Presented_Candidate__c p : [
            SELECT Candidate_Name__c, Candidate_Name__r.Name, Status__c, Joining_Date__c
            FROM Presented_Candidate__c
            WHERE Opportunity__c = :jobId AND Candidate_Name__c != null
              AND (Status__c IN :PLACED OR Joining_Date__c != null)
            WITH USER_MODE ORDER BY Joining_Date__c NULLS LAST, CreatedDate LIMIT 50
        ]) {
            Boolean dup = false;
            for (Person x : ctx.people) if (x.id == p.Candidate_Name__c) dup = true;
            if (dup || ctx.people.size() >= 5) continue;
            Person x = new Person();
            x.id = p.Candidate_Name__c;
            x.name = p.Candidate_Name__r.Name;
            x.status = p.Status__c;
            x.joiningDate = p.Joining_Date__c;
            ctx.people.add(x);
        }

        ctx.canRead = Schema.sObjectType.SOW__c.isAccessible();
        if (ctx.canRead) {
            for (SOW__c s : [
                SELECT Id, Name, Status__c, Start_Date__c, End_Date__c, Total_Value__c
                FROM SOW__c WHERE Opportunity_Name__c = :jobId WITH USER_MODE ORDER BY CreatedDate DESC LIMIT 20
            ]) {
                Sow w = new Sow();
                w.id = s.Id;
                w.name = s.Name;
                w.status = s.Status__c;
                w.startDate = s.Start_Date__c;
                w.endDate = s.End_Date__c;
                w.totalValue = s.Total_Value__c;
                ctx.sows.add(w);
            }
        }
        ctx.canCreate = Schema.sObjectType.SOW__c.isCreateable() && (ctx.won || !ctx.people.isEmpty());
        return ctx;
    }

    private static AuraHandledException aura(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}
