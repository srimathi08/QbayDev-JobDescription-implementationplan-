/**
 * Locked (password-protected) PDF handling: IntakeFileCheck, and its use in IntakeRouter, IntakeProcessor and the
 * acknowledgement. Also checks that readable files and readable "restricted" PDFs keep their normal result.
 */
@isTest
private class IntakeFileCheckTest {

    private static final String LOCKED = '%PDF-1.6\n1 0 obj\n<< /Type /Catalog >>\nendobj\n'
        + 'trailer\n<< /Size 4 /Root 1 0 R /Encrypt 3 0 R /ID [<A1B2> <A1B2>] >>\nstartxref\n120\n%%EOF';
    private static final String PLAIN = '%PDF-1.6\n1 0 obj\n<< /Type /Catalog >>\nendobj\n'
        + 'BT (Skills: Encryption, AES, network security) Tj ET\ntrailer\n<< /Size 4 /Root 1 0 R >>\n%%EOF';

    private static String emptyResumeJson() {
        return JSON.serialize(new Map<String, Object>{ 'documentType' => 'Resume', 'resumes' => new List<Object>{
            new Map<String, Object>{ 'account' => new Map<String, Object>{ 'name' => '', 'email' => '', 'phone' => '' } } } });
    }

    private static String emptyJdJson() {
        return JSON.serialize(new Map<String, Object>{ 'documentType' => 'Other', 'jobs' => new List<Object>() });
    }

    private static Id emailIntake(String fileName, String body) {
        Service__c s = new Service__c(Name = fileName, Source_Channel__c = 'Email', Status__c = 'New');
        insert s;
        insert new ContentVersion(Title = fileName, PathOnClient = fileName, VersionData = Blob.valueOf(body), FirstPublishLocationId = s.Id);
        return s.Id;
    }

    private static Service__c load(Id id) {
        return [SELECT Status__c, Status_Message__c FROM Service__c WHERE Id = :id];
    }

    // ---------------------------------------------------------------- detector

    @isTest
    static void findsEncryptAtEveryByteAlignment() {
        for (Integer pad = 0; pad < 6; pad++) {
            String body = '%PDF-1.4\n' + 'x'.repeat(pad) + 'trailer << /Size 5 /Encrypt 4 0 R >> padding text here';
            System.assert(IntakeFileCheck.isLockedPdf(Blob.valueOf(body)), 'alignment ' + pad);
            String plain = '%PDF-1.4\n' + 'x'.repeat(pad) + 'Skills: Encryption, AES and network security, padding';
            System.assert(!IntakeFileCheck.isLockedPdf(Blob.valueOf(plain)), 'the word Encryption is not a lock, alignment ' + pad);
        }
        System.assertEquals(3, IntakeFileCheck.buildPatterns().size());
        System.assert(!IntakeFileCheck.isLockedPdf((Blob) null));
        System.assert(!IntakeFileCheck.isLockedPdf(Blob.valueOf('%PDF')), 'too small');
        System.assert(IntakeFileCheck.lockedMessage('cv.pdf').contains(IntakeFileCheck.LOCKED_MARKER));
        System.assert(IntakeFileCheck.lockedMessage(null).startsWith('This file'));
    }

    @isTest
    static void checksOnlyPdfFiles() {
        Service__c s = new Service__c(Name = 'x', Source_Channel__c = 'Email', Status__c = 'New');
        insert s;
        ContentVersion pdf = new ContentVersion(Title = 'locked.pdf', PathOnClient = 'locked.pdf', VersionData = Blob.valueOf(LOCKED), FirstPublishLocationId = s.Id);
        ContentVersion txt = new ContentVersion(Title = 'locked.txt', PathOnClient = 'locked.txt', VersionData = Blob.valueOf(LOCKED), FirstPublishLocationId = s.Id);
        insert new List<ContentVersion>{ pdf, txt };
        Map<Id, ContentVersion> files = new Map<Id, ContentVersion>([
            SELECT Id, FileExtension, ContentSize FROM ContentVersion WHERE Id IN :new List<Id>{ pdf.Id, txt.Id }
        ]);
        System.assert(IntakeFileCheck.isLockedPdf(files.get(pdf.Id)));
        System.assert(IntakeFileCheck.isLockedPdf(files.get(pdf.Id)), 'cached result');
        System.assert(!IntakeFileCheck.isLockedPdf(files.get(txt.Id)), 'only PDF files are checked');
        System.assert(!IntakeFileCheck.isLockedPdf((ContentVersion) null));
    }

    // ---------------------------------------------------------------- email / WhatsApp router

    @isTest
    static void routerRejectsALockedPdfWithAClearReason() {
        Id svcId = emailIntake('cv_locked.pdf', LOCKED);
        IntakeRouter.mockResponse = '{"documentType":"Other","confidence":0.9,"reason":"The file content could not be read"}';
        Test.startTest();
        System.enqueueJob(new IntakeRouter(svcId));
        Test.stopTest();
        Service__c s = load(svcId);
        System.assertEquals('Rejected', s.Status__c);
        System.assert(s.Status_Message__c == IntakeRouter.PASSWORD_PDF_MESSAGE, s.Status_Message__c);
    }

    @isTest
    static void routerDoesNotRetryALockedPdfWhenTheAiFails() {
        Id svcId = emailIntake('cv_locked.pdf', LOCKED);
        IntakeRouter.mockResponse = 'not a json answer';
        Test.startTest();
        System.enqueueJob(new IntakeRouter(svcId));
        Test.stopTest();
        Service__c s = load(svcId);
        System.assertEquals('Rejected', s.Status__c, 'final: no automatic retry');
        System.assert(s.Status_Message__c == IntakeRouter.PASSWORD_PDF_MESSAGE, s.Status_Message__c);
    }

    @isTest
    static void routerKeepsTheOldResultForOtherFiles() {
        Id other = emailIntake('invoice.pdf', PLAIN);
        Id broken = emailIntake('cv.pdf', PLAIN);
        IntakeRouter.mockResponse = '{"documentType":"Other","confidence":0.9,"reason":"An invoice"}';
        Test.startTest();
        System.enqueueJob(new IntakeRouter(other));
        Test.stopTest();
        Service__c s = load(other);
        System.assertEquals('Rejected', s.Status__c);
        System.assert(s.Status_Message__c.startsWith('This file is not a resume or a job description'), s.Status_Message__c);
        System.assert(s.Status_Message__c != IntakeRouter.PASSWORD_PDF_MESSAGE);
    }

    @isTest
    static void routerStillRetriesAnUnlockedFileWhenTheAiFails() {
        Id svcId = emailIntake('cv.pdf', PLAIN);
        IntakeRouter.mockResponse = 'not a json answer';
        Test.startTest();
        System.enqueueJob(new IntakeRouter(svcId));
        Test.stopTest();
        System.assertEquals('Failed', load(svcId).Status__c, 'temporary AI errors are still retried');
    }

    // ---------------------------------------------------------------- Qbay Home upload (IntakeProcessor)

    @isTest
    static void uploadOfALockedPdfIsRejectedWithAClearReason() {
        Id auto = IntakeTestData.newIntake(null, 'locked_auto.pdf', LOCKED);
        CandidateCreationPrompt.mockResponse = emptyResumeJson();
        JobDescriptionCreationPrompt.mockResponse = emptyJdJson();
        Test.startTest();
        System.enqueueJob(new IntakeProcessor(auto));
        Test.stopTest();
        Service__c s = load(auto);
        System.assertEquals('Rejected', s.Status__c);
        System.assert(s.Status_Message__c == IntakeRouter.PASSWORD_PDF_MESSAGE, s.Status_Message__c);
    }

    @isTest
    static void uploadAsResumeOfALockedPdfIsRejectedWithAClearReason() {
        Id svcId = IntakeTestData.newIntake(IntakeController.TYPE_RESUME, 'locked_cv.pdf', LOCKED);
        CandidateCreationPrompt.mockResponse = emptyResumeJson();
        Test.startTest();
        System.enqueueJob(new IntakeProcessor(svcId));
        Test.stopTest();
        Service__c s = load(svcId);
        System.assertNotEquals('Completed', s.Status__c);
        if (s.Status__c == 'Rejected') System.assert(s.Status_Message__c == IntakeRouter.PASSWORD_PDF_MESSAGE, s.Status_Message__c);
    }

    @isTest
    static void readableRestrictedPdfIsProcessedNormally() {
        // a PDF with /Encrypt that the AI could read (print/copy restriction only): nothing changes
        Id svcId = IntakeTestData.newIntake(IntakeController.TYPE_RESUME, 'restricted_cv.pdf', LOCKED);
        CandidateCreationPrompt.mockResponse = IntakeTestData.resumeJson('Kavya Raman', 'kavya.raman@example.com', '+91 98400 11223');
        Test.startTest();
        System.enqueueJob(new IntakeProcessor(svcId));
        Test.stopTest();
        System.assertEquals('Completed', load(svcId).Status__c);
        System.assert(!IntakeProcessor.lockedAndUnread(null, IntakeTestData.resumeJson('A B', 'a@b.com', '9876543210')));
    }

    @isTest
    static void unreadableUnlockedUploadKeepsTheOldMessage() {
        Id auto = IntakeTestData.newIntake(null, 'scan.pdf', PLAIN);
        CandidateCreationPrompt.mockResponse = emptyResumeJson();
        JobDescriptionCreationPrompt.mockResponse = emptyJdJson();
        Test.startTest();
        System.enqueueJob(new IntakeProcessor(auto));
        Test.stopTest();
        Service__c s = load(auto);
        System.assertEquals('Rejected', s.Status__c);
        System.assertEquals('This file does not look like a resume or a job description. Nothing was created.', s.Status_Message__c);
    }

    // ---------------------------------------------------------------- acknowledgement

    @isTest
    static void acknowledgementExplainsTheLock() {
        Service__c s = new Service__c(Name = 'cv_locked.pdf', Status__c = 'Rejected', Source_Channel__c = 'Email',
            Status_Message__c = IntakeFileCheck.lockedMessage('cv_locked.pdf'));
        parseEmail.AckLine l = parseEmail.lineFor(s, 'https://example.my.salesforce.com', IntakeRouter.getSettings());
        System.assertEquals('error', l.kind);
        System.assertEquals('could not be read (it is password-protected)', l.text);
        System.assert(l.action.contains('without a password'));

        // the WhatsApp/earlier message (IntakeRouter.PASSWORD_PDF_MESSAGE) gets the same reply line
        Service__c whatsappStyle = new Service__c(Name = 'cv.pdf', Status__c = 'Rejected', Source_Channel__c = 'Email',
            Status_Message__c = IntakeRouter.PASSWORD_PDF_MESSAGE);
        System.assertEquals('could not be read (it is password-protected)',
            parseEmail.lineFor(whatsappStyle, 'https://example.my.salesforce.com', IntakeRouter.getSettings()).text);

        // the old "scanned or password-protected" hint of other rejections is not mistaken for a lock
        Service__c other = new Service__c(Name = 'x.pdf', Status__c = 'Rejected', Source_Channel__c = 'Email',
            Status_Message__c = 'This file is not a resume or a job description. If it is a resume or job description that was '
                + 'scanned or is password-protected, please send it as a text-based PDF or DOCX. Nothing was created.');
        System.assertNotEquals('could not be read (it is password-protected)',
            parseEmail.lineFor(other, 'https://example.my.salesforce.com', IntakeRouter.getSettings()).text);
    }
}