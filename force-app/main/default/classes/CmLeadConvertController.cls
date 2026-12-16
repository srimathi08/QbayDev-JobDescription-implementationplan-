/**
 * Candidate Matching tab - Lead conversion (07-12-2026, CM-03).
 * Uses Database.LeadConvert with the org's own converted lead status. The defaults follow what the org already does
 * when a client sends a JD (JobDescriptionCreationController): a NEW account becomes a Direct Customer
 * (Account_Type__c = Customer), the contact is External, and the opportunity is a Resourcing job at Discovery.
 * An existing account chosen by the user is never changed. The user can skip the opportunity.
 */
public with sharing class CmLeadConvertController {

    public class AccountOption {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String sub;
    }
    public class Info {
        @AuraEnabled public Id leadId;
        @AuraEnabled public String name;
        @AuraEnabled public String company;
        @AuraEnabled public String email;
        @AuraEnabled public String status;
        @AuraEnabled public Boolean converted;
        @AuraEnabled public String opportunityName;
        @AuraEnabled public List<AccountOption> accounts = new List<AccountOption>();
    }
    public class Result {
        @AuraEnabled public Id accountId;
        @AuraEnabled public Id contactId;
        @AuraEnabled public Id opportunityId;
        @AuraEnabled public String opportunityName;
    }

    static final Set<String> PEOPLE_TYPES = new Set<String>{ 'Candidates', 'Employee', 'Contractor' };

    /** The lead, a suggested opportunity name, and existing client accounts whose name matches the company. */
    @AuraEnabled
    public static Info getConvertInfo(Id leadId) {
        if (leadId == null) throw aura('Choose a lead.');
        try {
            Lead l = [SELECT Id, Name, Company, Email, Status, IsConverted FROM Lead WHERE Id = :leadId WITH USER_MODE];
            Info i = new Info();
            i.leadId = l.Id;
            i.name = l.Name;
            i.company = l.Company;
            i.email = l.Email;
            i.status = l.Status;
            i.converted = l.IsConverted;
            i.opportunityName = (String.isBlank(l.Company) ? l.Name : l.Company) + ' - ' + Date.today().format();
            if (String.isNotBlank(l.Company)) {
                String exact = l.Company.trim();
                String starts = exact + '%';
                for (Account a : [
                    SELECT Id, Name, RecordType.Name, Owner.Name FROM Account
                    WHERE (Name = :exact OR Name LIKE :starts) AND RecordType.DeveloperName NOT IN :PEOPLE_TYPES
                    WITH USER_MODE ORDER BY LastModifiedDate DESC LIMIT 6
                ]) {
                    AccountOption o = new AccountOption();
                    o.id = a.Id;
                    o.name = a.Name;
                    o.sub = String.join(new List<String>{ a.RecordType?.Name == null ? 'No record type' : a.RecordType.Name, 'owner ' + a.Owner?.Name }, ' · ');
                    i.accounts.add(o);
                }
            }
            return i;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmLeadConvertController', 'getConvertInfo');
            throw aura(CmErrors.friendly('Could not read the lead', e));
        }
    }

    /**
     * Converts the lead. accountId = an existing account to attach to (null = create one);
     * createOpportunity = false to skip the opportunity.
     */
    @AuraEnabled
    public static Result convertLead(Id leadId, Id accountId, Boolean createOpportunity, String opportunityName) {
        if (leadId == null) throw aura('Choose a lead.');
        Boolean withOpp = createOpportunity != false;
        LeadStatus converted = [SELECT MasterLabel FROM LeadStatus WHERE IsConverted = true ORDER BY SortOrder LIMIT 1];
        Savepoint sp = Database.setSavepoint();
        try {
            // a new client account is created first with the org's defaults (as a JD from a client does), so the
            // opportunity's account lookup filter is met during the conversion
            Id targetAccount = accountId;
            if (targetAccount == null) {
                Lead l = [SELECT Company, Name, Phone, Website FROM Lead WHERE Id = :leadId WITH USER_MODE];
                Account a = new Account(Name = (String.isBlank(l.Company) ? l.Name : l.Company).left(255), Account_Type__c = 'Customer',
                    Phone = l.Phone, Website = l.Website);
                Id clientRt = rtId('Account', 'Direct_Customers');
                if (clientRt != null) a.RecordTypeId = clientRt;
                insert as user a;
                targetAccount = a.Id;
            }
            Database.LeadConvert lc = new Database.LeadConvert();
            lc.setLeadId(leadId);
            lc.setConvertedStatus(converted.MasterLabel);
            lc.setAccountId(targetAccount);
            lc.setDoNotCreateOpportunity(!withOpp);
            if (withOpp && String.isNotBlank(opportunityName)) lc.setOpportunityName(opportunityName.trim().left(120));
            Database.LeadConvertResult r = Database.convertLead(lc, AccessLevel.USER_MODE);
            if (!r.isSuccess()) throw aura(r.getErrors()[0].getMessage());

            Result out = new Result();
            out.accountId = r.getAccountId();
            out.contactId = r.getContactId();
            out.opportunityId = r.getOpportunityId();

            // the org's defaults for the records this conversion created (an existing account is never changed)
            Id externalRt = rtId('Contact', 'External');
            if (out.contactId != null && externalRt != null) {
                update as user new Contact(Id = out.contactId, RecordTypeId = externalRt);
            }
            if (out.opportunityId != null) {
                Opportunity o = new Opportunity(Id = out.opportunityId, StageName = 'Discovery', Date_Received__c = Date.today());
                Id resourcingRt = rtId('Opportunity', 'Resourcing');
                if (resourcingRt != null) o.RecordTypeId = resourcingRt;
                update as user o;
                out.opportunityName = [SELECT Name FROM Opportunity WHERE Id = :out.opportunityId].Name;
            }
            return out;
        } catch (AuraHandledException e) {
            Database.rollback(sp);
            throw e;
        } catch (DmlException e) {
            Database.rollback(sp);
            UtilityClass.createElog(e, 'CmLeadConvertController', 'convertLead');
            throw aura(e.getDmlMessage(0));
        } catch (Exception e) {
            Database.rollback(sp);
            UtilityClass.createElog(e, 'CmLeadConvertController', 'convertLead');
            throw aura(CmErrors.friendly('Could not convert the lead', e));
        }
    }

    static Id rtId(String sobj, String devName) {
        Schema.RecordTypeInfo i = Schema.getGlobalDescribe().get(sobj).getDescribe().getRecordTypeInfosByDeveloperName().get(devName);
        return i == null || !i.isActive() ? null : i.getRecordTypeId();
    }
    static AuraHandledException aura(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}