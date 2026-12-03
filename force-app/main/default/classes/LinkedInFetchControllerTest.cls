@isTest
public class LinkedInFetchControllerTest {

    public static final String PROFILE_JSON = '{"profileUrl":"https://www.linkedin.com/in/ravi-kumar-sfdc/?trk=x",'
        + '"name":"Ravi Kumar","headline":"Senior Salesforce Developer at Acme Tech","location":"Chennai, Tamil Nadu, India",'
        + '"about":"Apex and LWC developer.",'
        + '"experience":[{"title":"Senior Salesforce Developer","company":"Acme Tech","dates":"Jan 2021 - Present","location":"Chennai","description":"Apex triggers, LWC"},'
        + '{"title":"Developer","company":"Nimbus Systems","dates":"Jun 2018 - Dec 2020","location":"Bengaluru","description":"SOQL, integrations"}],'
        + '"education":[{"school":"Anna University","degree":"B.E. Computer Science","dates":"2014 - 2018"}],'
        + '"skills":["Apex","Lightning Web Components","SOQL","Apex"],"extractorVersion":"1.0"}';

    public static Id rt(String sobj, String devName) {
        return [SELECT Id FROM RecordType WHERE SObjectType = :sobj AND DeveloperName = :devName LIMIT 1].Id;
    }

    public static Account candidate(Boolean consent) {
        Account a = new Account(Name = 'Ravi Kumar', RecordTypeId = rt('Account', 'Candidates'),
            Designation__c = 'Salesforce Developer', Years_of_Experience__c = '6 years',
            Current_Organization__c = 'Acme Tech', LinkedIn_Consent__c = consent);
        insert a;
        return a;
    }

    @isTest
    static void savesProfileAndQueuesScoring() {
        Account a = candidate(true);
        Test.startTest();
        LinkedInFetchController.SaveResult res = LinkedInFetchController.saveProfile(a.Id, PROFILE_JSON, false);
        Test.stopTest();

        System.assert(res.saved, res.message);
        Account u = [SELECT LinkedIn__c, LinkedIn_Status__c, LinkedIn_Headline__c, LinkedIn_Skills__c, LinkedIn_Experience__c,
                            LinkedIn_Education__c, LinkedIn_Captured_By__c, LinkedIn_Data_Hash__c FROM Account WHERE Id = :a.Id];
        System.assertEquals('https://www.linkedin.com/in/ravi-kumar-sfdc', u.LinkedIn__c);
        System.assertEquals('Captured', u.LinkedIn_Status__c);
        System.assertEquals('Apex, Lightning Web Components, SOQL', u.LinkedIn_Skills__c, 'duplicates removed');
        System.assert(u.LinkedIn_Experience__c.contains('Acme Tech'));
        System.assert(u.LinkedIn_Education__c.contains('Anna University'));
        System.assertEquals(UserInfo.getUserId(), u.LinkedIn_Captured_By__c);
        System.assertEquals(64, u.LinkedIn_Data_Hash__c.length());

        LinkedInFetchController.Card c = LinkedInFetchController.getCard(a.Id);
        System.assertEquals('Captured', c.status);
        System.assertEquals(1, c.usedToday);
        System.assert(c.searchUrl.endsWith('keywords=Ravi+Kumar'), 'name only, no employer: ' + c.searchUrl);
    }

    @isTest
    static void keepsExistingLinkedInUrl() {
        Account a = candidate(true);
        a.LinkedIn__c = 'https://linkedin.com/in/ravi-old';
        update a;
        LinkedInFetchController.saveProfile(a.Id, PROFILE_JSON, false);
        System.assertEquals('https://linkedin.com/in/ravi-old', [SELECT LinkedIn__c FROM Account WHERE Id = :a.Id].LinkedIn__c);
    }

    @isTest
    static void asksBeforeSavingAnotherPersonsProfile() {
        Account a = candidate(true);
        String other = PROFILE_JSON.replace('"name":"Ravi Kumar"', '"name":"Priya Sharma"');
        LinkedInFetchController.SaveResult res = LinkedInFetchController.saveProfile(a.Id, other, false);
        System.assert(res.needsConfirm);
        System.assert(!res.saved);
        System.assertEquals(null, [SELECT LinkedIn_Status__c FROM Account WHERE Id = :a.Id].LinkedIn_Status__c);

        res = LinkedInFetchController.saveProfile(a.Id, other, true);
        System.assert(res.saved);
    }

    @isTest
    static void blocksWithoutConsentOrOverLimitOrSwitchedOff() {
        Account a = candidate(false);
        try {
            LinkedInFetchController.saveProfile(a.Id, PROFILE_JSON, false);
            System.assert(false, 'consent missing should fail');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('consent'), e.getMessage());
        }

        LinkedInFetchController.setConsent(a.Id, true);
        LinkedInFetchController.limitOverride = 0;
        try {
            LinkedInFetchController.saveProfile(a.Id, PROFILE_JSON, false);
            System.assert(false, 'limit should fail');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('limit'), e.getMessage());
        }

        LinkedInFetchController.limitOverride = null;
        LinkedInFetchController.enabledOverride = false;
        try {
            LinkedInFetchController.saveProfile(a.Id, PROFILE_JSON, false);
            System.assert(false, 'switched off should fail');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('switched off'), e.getMessage());
        }
    }

    @isTest
    static void rejectsEmptyOrNonProfilePages() {
        Account a = candidate(true);
        try {
            LinkedInFetchController.saveProfile(a.Id, '{"profileUrl":"https://www.linkedin.com/in/x"}', false);
            System.assert(false, 'empty profile should fail');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('did not show a profile'), e.getMessage());
        }
        try {
            LinkedInFetchController.saveProfile(a.Id, PROFILE_JSON.replace('linkedin.com/in/', 'linkedin.com/company/'), false);
            System.assert(false, 'company page should fail');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('not a LinkedIn profile'), e.getMessage());
        }
        try {
            // name and headline only (what LinkedIn's new layout gave the 1.x reader)
            LinkedInFetchController.saveProfile(a.Id,
                '{"profileUrl":"https://www.linkedin.com/in/x","name":"Test Candidate","headline":"Tester","experience":[],"education":[],"skills":[]}', false);
            System.assert(false, 'name-only profile should fail');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Incomplete read'), e.getMessage());
        }
        System.assertEquals(null, [SELECT LinkedIn_Status__c FROM Account WHERE Id = :a.Id].LinkedIn_Status__c);
        LinkedInFetchController.markResult(a.Id, 'Failed');
        System.assertEquals('Failed', [SELECT LinkedIn_Status__c FROM Account WHERE Id = :a.Id].LinkedIn_Status__c);
        try {
            LinkedInFetchController.markResult(a.Id, 'Captured');
            System.assert(false, 'only Not found / Failed allowed');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Unknown status'));
        }
    }

    @isTest
    static void mapperBuildsMatchingProfile() {
        LinkedInProfileMapper.Profile p = LinkedInProfileMapper.parse(PROFILE_JSON);
        JobMatchEngine.PersonProfile person = LinkedInProfileMapper.toPerson(null, p);
        System.assertEquals('Senior Salesforce Developer', person.designation);
        System.assertEquals(Date.today().year() - 2018, person.years.intValue());
        System.assert(person.skillKeys.contains('lwc'), String.valueOf(person.skillKeys));
        System.assertEquals(3, person.skillKeys.size());
        System.assert(LinkedInProfileMapper.sameName('Ravi Kumar S', 'Ravi Kumar'));
        System.assert(!LinkedInProfileMapper.sameName('Ravi Kumar', 'Priya Sharma'));
        System.assertEquals(null, LinkedInProfileMapper.canonicalUrl('https://www.linkedin.com/company/acme'));
        System.assertEquals('https://www.linkedin.com/in/abc', LinkedInProfileMapper.canonicalUrl('https://in.linkedin.com/in/ABC/details'));
        try {
            LinkedInProfileMapper.parse('not json');
            System.assert(false);
        } catch (LinkedInProfileMapper.ProfileException e) {
            System.assert(e.getMessage().contains('could not be read'));
        }
    }
}
