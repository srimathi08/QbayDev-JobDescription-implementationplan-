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
        // Jun 2018 - Dec 2020 and Jan 2021 - Present join up: Jun 2018 to this month
        Integer months = Date.today().year() * 12 + Date.today().month() - (2018 * 12 + 6) + 1;
        System.assertEquals((months / 12.0).setScale(1, RoundingMode.HALF_UP), person.years);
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

    // 03-12-2026: extension 1.2.0 sends certifications and projects; years count the months actually worked
    public static final String FULL_JSON = '{"profileUrl":"https://www.linkedin.com/in/sri-test","name":"Sri Test",'
        + '"headline":"Salesforce Administrator","location":"Chennai, Tamil Nadu, India","about":"Admin who also tests.",'
        + '"experience":[{"title":"Salesforce Administrator","company":"Quadrobay","dates":"May 2022 - Nov 2023 · 1 yr 7 mos","description":"Flows and reports"},'
        + '{"title":"Intern","company":"Quadrobay","dates":"Sep 2023 - Dec 2023","description":""}],'
        + '"education":[{"school":"Sona College","degree":"BSc Mathematics","dates":"2018 - 2021"}],'
        + '"skills":["HTML","Flows"],'
        + '"certifications":[{"name":"Salesforce Certified Administrator","issuer":"Salesforce","dates":"Issued Mar 2023"},{"name":"","issuer":"x"}],'
        + '"projects":[{"name":"Lead routing","dates":"Jan 2023 - Mar 2023","description":"Round robin assignment","skills":"Apex, Selenium"}],'
        + '"extractorVersion":"2.2"}';

    @isTest
    static void certificationsProjectsAndRealYears() {
        LinkedInProfileMapper.Profile p = LinkedInProfileMapper.parse(FULL_JSON);
        System.assertEquals(1.7, LinkedInProfileMapper.yearsOfExperience(p), 'May 2022 - Dec 2023 = 20 months, overlap counted once');

        JobMatchEngine.PersonProfile person = LinkedInProfileMapper.toPerson(null, p);
        System.assertEquals(new List<String>{ 'Salesforce Certified Administrator' }, person.certs, 'blank names skipped');
        System.assert(person.projectSkills.contains('Lead routing: Apex, Selenium: Round robin assignment'), person.projectSkills);
        System.assert(person.corpus.contains(' selenium '), 'project skills count for job skills');
        System.assertEquals('1.7 years', person.yearsText);

        Account a = new Account();
        LinkedInProfileMapper.applyTo(a, p);
        System.assertEquals('Salesforce Certified Administrator | Salesforce | Issued Mar 2023', a.LinkedIn_Certifications__c);
        System.assert(a.LinkedIn_Projects__c.startsWith('Lead routing | Jan 2023 - Mar 2023 | Skills: Apex, Selenium'), a.LinkedIn_Projects__c);
        System.assertEquals('Chennai, Tamil Nadu, India', a.LinkedIn_Location__c);
        System.assertEquals('Admin who also tests.', a.LinkedIn_About__c);
        System.assert(a.LinkedIn_Experience__c.contains('\n    Flows and reports'), a.LinkedIn_Experience__c);

        // a certified LinkedIn profile earns the certification points on a job that names the certificate
        Opportunity job = new Opportunity(Name = 'Admin', Skills_Required__c = 'Flows, Selenium',
            Required_Qualifications__c = 'Salesforce Administrator certification', Role_Required__c = 'Salesforce Administrator');
        JobMatchEngine.QuickFit qf = JobMatchEngine.quickFit(JobMatchEngine.jobProfile(job), person);
        System.assertEquals(10, qf.certifications);
        System.assertEquals(50, qf.skills, 'Flows from skills, Selenium from a project');

        // old JSON without the new lists keeps its hash, so unchanged profiles are not re-scored
        LinkedInProfileMapper.Profile old = LinkedInProfileMapper.parse(PROFILE_JSON);
        String before = LinkedInProfileMapper.hashOf(old);
        old.certifications = new List<LinkedInProfileMapper.Cert>();
        System.assertEquals(before, LinkedInProfileMapper.hashOf(old));
        System.assertNotEquals(before, LinkedInProfileMapper.hashOf(p));
    }
}
