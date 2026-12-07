@isTest
private class CmLeadConvertControllerTest {

    @testSetup
    static void setup() {
        insert new Account(Name = 'Acme Software', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Direct_Customers'));
        insert new List<Lead>{
            new Lead(FirstName = 'Asha', LastName = 'Rao', Company = 'Acme Software', Email = 'asha@example.com'),
            new Lead(FirstName = 'Vikram', LastName = 'Iyer', Company = 'Brand New Labs', Email = 'vikram@example.com')
        };
    }

    static Lead lead(String last) {
        return [SELECT Id FROM Lead WHERE LastName = :last LIMIT 1];
    }

    @isTest
    static void infoSuggestsTheMatchingAccount() {
        CmLeadConvertController.Info i = CmLeadConvertController.getConvertInfo(lead('Rao').Id);
        System.assertEquals('Acme Software', i.company);
        System.assertEquals(false, i.converted);
        System.assertEquals(1, i.accounts.size(), 'the existing client');
        System.assert(i.opportunityName.startsWith('Acme Software - '));
    }

    @isTest
    static void convertsIntoTheExistingAccountWithoutOpportunity() {
        Account acme = [SELECT Id, RecordTypeId FROM Account WHERE Name = 'Acme Software'];
        Test.startTest();
        CmLeadConvertController.Result r = CmLeadConvertController.convertLead(lead('Rao').Id, acme.Id, false, null);
        Test.stopTest();
        System.assertEquals(acme.Id, r.accountId);
        System.assertEquals(null, r.opportunityId, 'no opportunity asked for');
        System.assertNotEquals(null, r.contactId);
        System.assertEquals(acme.RecordTypeId, [SELECT RecordTypeId FROM Account WHERE Id = :acme.Id].RecordTypeId, 'existing account untouched');
        System.assertEquals(true, [SELECT IsConverted FROM Lead WHERE Id = :lead('Rao').Id].IsConverted);
    }

    @isTest
    static void newAccountGetsTheOrgDefaults() {
        Test.startTest();
        CmLeadConvertController.Result r = CmLeadConvertController.convertLead(lead('Iyer').Id, null, true, 'Brand New Labs - Java team');
        Test.stopTest();
        Account a = [SELECT RecordType.DeveloperName, Account_Type__c FROM Account WHERE Id = :r.accountId];
        System.assertEquals('Direct_Customers', a.RecordType.DeveloperName);
        System.assertEquals('Customer', a.Account_Type__c);
        Opportunity o = [SELECT RecordType.DeveloperName, StageName, Name FROM Opportunity WHERE Id = :r.opportunityId];
        System.assertEquals('Resourcing', o.RecordType.DeveloperName);
        System.assertEquals('Discovery', o.StageName);
        System.assertEquals('Brand New Labs - Java team', r.opportunityName);
        System.assertEquals('External', [SELECT RecordType.DeveloperName FROM Contact WHERE Id = :r.contactId].RecordType.DeveloperName);
    }

    @isTest
    static void refusesBadInput() {
        try {
            CmLeadConvertController.getConvertInfo(null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Choose a lead'));
        }
        try {
            CmLeadConvertController.convertLead(null, null, true, null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Choose a lead'));
        }
        Id leadId = lead('Iyer').Id;
        CmLeadConvertController.convertLead(leadId, null, false, null);
        try {
            CmLeadConvertController.convertLead(leadId, null, false, null);
            System.assert(false, 'already converted');
        } catch (AuraHandledException e) {
            System.assertNotEquals(null, e.getMessage());
        }
    }
}
