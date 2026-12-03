/**
 * UP-20 (30-11-2026): a resume with a name but no contact details matched an existing candidate by name.
 * When the same file is uploaded again on Qbay Home, the recruiter must still be able to add contact details
 * (a different person with the same name) instead of getting "This exact file was already uploaded".
 */
@IsTest
private class IntakeNameDuplicateRepeatTest {

    static final String BODY = 'name-only-resume-bytes';

    static String nameOnlyJson(String name) {
        Map<String, Object> root = (Map<String, Object>) JSON.deserializeUntyped(IntakeTestData.resumeJson(name, null, null));
        Map<String, Object> acc = (Map<String, Object>) ((Map<String, Object>) ((List<Object>) root.get('resumes'))[0]).get('account');
        acc.put('linkedin', '');
        acc.put('phone', '');
        acc.put('email', '');
        return JSON.serialize(root);
    }

    /** The earlier upload of the same file, finished as a name match. */
    static Id earlierNameDuplicate(String channel, Id existingId) {
        Service__c first = new Service__c(Name = 'Resume_NameOnly_NoContact.pdf', Source_Channel__c = channel,
            Requested_Type__c = IntakeController.TYPE_RESUME, Status__c = 'Duplicate', Account__c = existingId,
            Status_Message__c = IntakeProcessor.NAME_DUPLICATE_PREFIX + 'a candidate named Arjun Kumar already exists. Nothing was created.',
            AI_Response__c = nameOnlyJson('Arjun Kumar'), Request_Key__c = 'first-' + Crypto.getRandomInteger(),
            File_Checksum__c = [SELECT Checksum FROM ContentVersion WHERE Id = :seedFile().Id].Checksum);
        insert first;
        return first.Id;
    }

    static ContentVersion seedFile() {
        List<ContentVersion> existing = [SELECT Id FROM ContentVersion WHERE Title = 'seed-name-only' LIMIT 1];
        if (!existing.isEmpty()) return existing[0];
        ContentVersion cv = new ContentVersion(Title = 'seed-name-only', PathOnClient = 'seed.pdf', VersionData = Blob.valueOf(BODY));
        insert cv;
        return cv;
    }

    static Id existingCandidate() {
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Account a = new Account(Name = 'Arjun Kumar', RecordTypeId = rt);
        insert a;
        return a.Id;
    }

    @IsTest
    static void repeatedUploadKeepsAddContactDetails() {
        Id existingId = existingCandidate();
        earlierNameDuplicate(IntakeProcessor.CHANNEL_UI, existingId);
        Id again = IntakeTestData.newIntake(IntakeController.TYPE_RESUME, 'Resume_NameOnly_NoContact.pdf', BODY);

        Test.startTest();
        System.enqueueJob(new IntakeProcessor(again));
        Test.stopTest();

        IntakeController.IntakeStatus st = IntakeController.getStatus(new List<Id>{ again })[0];
        System.assertEquals('Duplicate', st.status);
        System.assert(st.message.startsWith(IntakeProcessor.NAME_DUPLICATE_PREFIX), st.message);
        System.assert(st.message.contains('If it is a different person'), st.message);
        System.assertEquals(true, st.canReview, 'recruiter can add contact details');
        System.assertEquals(existingId, st.accountId);

        // a different person: add an email and continue
        IntakeController.IntakeStatus done = IntakeController.completeReview(again, 'arjun.other@example.com', null, null);
        System.assertEquals('Completed', done.status, done.message);
        System.assertNotEquals(existingId, done.accountId, 'a new candidate is created');
    }

    @IsTest
    static void earlierResultFromWhatsAppAlsoKeepsReview() {
        Id existingId = existingCandidate();
        earlierNameDuplicate('WhatsApp', existingId);
        Id again = IntakeTestData.newIntake(IntakeController.TYPE_RESUME, 'Resume_NameOnly_NoContact.pdf', BODY);
        Test.startTest();
        System.enqueueJob(new IntakeProcessor(again));
        Test.stopTest();
        System.assertEquals(true, IntakeController.getStatus(new List<Id>{ again })[0].canReview);
    }

    @IsTest
    static void emailUploadKeepsPlainMessage() {
        Id existingId = existingCandidate();
        earlierNameDuplicate(IntakeProcessor.CHANNEL_UI, existingId);
        Id again = IntakeTestData.newIntake(IntakeController.TYPE_RESUME, 'Resume_NameOnly_NoContact.pdf', BODY);
        update new Service__c(Id = again, Source_Channel__c = 'Email');
        Test.startTest();
        System.enqueueJob(new IntakeProcessor(again));
        Test.stopTest();
        Service__c s = [SELECT Status__c, Status_Message__c FROM Service__c WHERE Id = :again];
        System.assertEquals('Duplicate', s.Status__c);
        System.assert(s.Status_Message__c.startsWith('This exact file was already uploaded'), 'email and WhatsApp unchanged');
    }
}
