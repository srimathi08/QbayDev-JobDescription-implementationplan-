/**
 * P12 Shared Apex Services (07-12-2026): every call that moved to AiService / FileTextService is run twice on the
 * same input, once with its area switch off (the previous code) and once on (the shared service). The results,
 * and the errors with their messages, must be the same.
 */
@isTest
private class SharedServicesSwitchTest {

    private static IntakeRouter.Settings cfg() {
        return IntakeRouter.getSettings();
    }

    /** Result text, or the error's type and message. */
    private abstract class Call {
        protected abstract String run();
        String safe() {
            try { return 'OK: ' + run(); } catch (Exception e) { return 'ERROR ' + e.getTypeName() + ': ' + e.getMessage(); }
        }
    }

    private class ResumePrompt extends Call {
        String doc;
        ResumePrompt(String doc) { this.doc = doc; }
        protected override String run() { return CandidateCreationPrompt.generate(doc); }
    }
    private class JdPrompt extends Call {
        Id svc;
        JdPrompt(Id svc) { this.svc = svc; }
        protected override String run() { return JobDescriptionCreationPrompt.generate(svc); }
    }
    private class JobFit extends Call {
        protected override String run() { return JobMatchJob.callPrompt('Senior Salesforce Developer, Apex', 'Karthik, 4 years Apex'); }
    }
    private class LinkedInCall extends Call {
        protected override String run() {
            return LinkedInScoreJob.callPrompt('Qbay_Profile_Compare', new Map<String, String>{
                'Input:job' => 'Apex developer', 'Input:resume' => 'Apex 4 years', 'Input:linkedin' => 'Apex' }, LinkedInScoreJob.mockCompare);
        }
    }
    private class AskData extends Call {
        protected override String run() { return DataAskService.callPrompt('opportunities this week', 'Opportunity(Id, Name)'); }
    }

    // ---------------- Creation (Srimathi) ----------------

    @isTest
    static void resumeAndJdPromptsGiveTheSameAnswer() {
        Service__c s = new Service__c(Name = 'jd.pdf', Source_Channel__c = 'UI Upload', Status__c = 'New');
        insert s;
        for (String answer : new List<String>{ '{"documentType":"Resume","resumes":[]}', '', ' ', null }) {
            CandidateCreationPrompt.mockResponse = answer;
            JobDescriptionCreationPrompt.mockResponse = answer;
            cfg().sharedServicesCreation = false;
            String r1 = new ResumePrompt('069000000000001AAA').safe(), j1 = new JdPrompt(s.Id).safe();
            cfg().sharedServicesCreation = true;
            String r2 = new ResumePrompt('069000000000001AAA').safe(), j2 = new JdPrompt(s.Id).safe();
            cfg().sharedServicesCreation = false;
            System.assertEquals(r1, r2, 'resume prompt, answer ' + answer);
            System.assertEquals(j1, j2, 'JD prompt, answer ' + answer);
        }
    }

    @isTest
    static void lockedPdfCheckInIntakeProcessorIsTheSame() {
        Service__c s = new Service__c(Name = 'locked.pdf', Source_Channel__c = 'UI Upload', Status__c = 'New');
        insert s;
        insert new List<ContentVersion>{
            new ContentVersion(Title = 'locked', PathOnClient = 'locked.pdf', FirstPublishLocationId = s.Id,
                VersionData = Blob.valueOf('%PDF-1.7 trailer << /Encrypt 12 0 R /Filter /Standard /V 4 /O (a) /U (b) >> %%EOF')),
            new ContentVersion(Title = 'plain', PathOnClient = 'plain.pdf', FirstPublishLocationId = s.Id,
                VersionData = Blob.valueOf('%PDF-1.7 a normal resume with Encryption skills %%EOF padding padding'))
        };
        for (ContentVersion cv : [SELECT Id, Title, FileExtension, ContentSize FROM ContentVersion WHERE FirstPublishLocationId = :s.Id]) {
            for (String raw : new List<String>{ null, '{"documentType":"Other"}' }) {
                cfg().sharedServicesCreation = false;
                Boolean before = IntakeProcessor.lockedAndUnread(cv, raw);
                cfg().sharedServicesCreation = true;
                Boolean after = IntakeProcessor.lockedAndUnread(cv, raw);
                cfg().sharedServicesCreation = false;
                System.assertEquals(before, after, cv.Title + ' / ' + raw);
            }
        }
    }

    @isTest
    static void intakeProcessorTextCopyIsTheSame() {
        // the shared copy must match IntakeProcessor's own: file title printed in the PDF, no loop guard, 50 characters
        Compression.ZipWriter w = new Compression.ZipWriter();
        w.addEntry('word/document.xml', Blob.valueOf('<w:document xmlns:w="x"><w:body><w:p><w:r><w:t>'
            + 'Karthik Iyer, Full Stack Developer, Chennai, karthik.iyer@example.com, +91 90031 45678'
            + '</w:t></w:r></w:p></w:body></w:document>'));
        Blob docx = w.getArchive();
        Service__c s = new Service__c(Name = 'cv.docx', Source_Channel__c = 'UI Upload', Status__c = 'New');
        insert s;
        ContentVersion cv = new ContentVersion(Title = 'cv', PathOnClient = 'cv.docx', VersionData = docx, FirstPublishLocationId = s.Id);
        insert cv;
        cv = [SELECT Id, Title, FileExtension, ContentSize FROM ContentVersion WHERE Id = :cv.Id];

        System.assertEquals(true, FileTextService.createTextCopy(s.Id, cv, 50, cv.Title, false));
        System.assertEquals(true, FileTextService.createTextCopy(s.Id, cv, 50, cv.Title, false), 'no loop guard, as in IntakeProcessor');
        System.assertEquals(false, FileTextService.createTextCopy(s.Id, cv, 50, cv.Title, true), 'loop guard, as in IntakeRouter');
        System.assertEquals(false, FileTextService.createTextCopy(s.Id, cv, 5000, cv.Title, false), 'too little text');
        List<ContentVersion> copies = [SELECT Title, PathOnClient FROM ContentVersion WHERE FirstPublishLocationId = :s.Id
                                       AND Title LIKE '%(text copy)'];
        System.assertEquals(2, copies.size());
        System.assertEquals('cv' + IntakeProcessor.TEXT_COPY_SUFFIX, copies[0].Title);
        // in tests no PDF is made (same as parseEmail.bodyAsPdf), so the copy is a .txt, exactly as before
        System.assertEquals(parseEmail.bodyAsPdf(cv.Title, 'x') == null, copies[0].PathOnClient.endsWith('.txt'));
    }

    // ---------------- WhatsApp (Sathish) ----------------

    @isTest
    static void whatsAppLockedPdfCheckIsTheSame() {
        for (Blob b : new List<Blob>{
                Blob.valueOf('%PDF-1.7 x/Encrypt 5 0 R /Filter /Standard /V 4 /O (x) /U (y) >> %%EOF'),
                Blob.valueOf('%PDF-1.7 a normal resume %%EOF'), Blob.valueOf(''), null }) {
            System.assertEquals(IntakeRouter.isPasswordProtectedPdf(b), FileTextService.isPasswordProtectedPdf(b));
        }
    }

    // ---------------- Matching (Srimathi) ----------------

    @isTest
    static void matchingAiCallsAndJsonAreTheSame() {
        for (String answer : new List<String>{ '```json\n{"score": 88, "strengths": "Apex", "gaps": "SOQL"}\n```', 'not json', '', null }) {
            JobMatchJob.mockResponse = answer;
            LinkedInScoreJob.mockCompare = answer;
            cfg().sharedServicesMatching = false;
            String f1 = new JobFit().safe(), l1 = new LinkedInCall().safe(), c1 = JobMatchJob.cleanJson(answer);
            String p1;
            try { p1 = String.valueOf(LinkedInScoreJob.parseJson(answer)); } catch (Exception e) { p1 = 'ERROR ' + e.getTypeName(); }
            cfg().sharedServicesMatching = true;
            String f2 = new JobFit().safe(), l2 = new LinkedInCall().safe(), c2 = JobMatchJob.cleanJson(answer);
            String p2;
            try { p2 = String.valueOf(LinkedInScoreJob.parseJson(answer)); } catch (Exception e) { p2 = 'ERROR ' + e.getTypeName(); }
            cfg().sharedServicesMatching = false;
            System.assertEquals(f1, f2, 'job fit, answer ' + answer);
            System.assertEquals(l1, l2, 'LinkedIn compare, answer ' + answer);
            System.assertEquals(c1, c2, 'cleanJson, answer ' + answer);
            System.assertEquals(p1, p2, 'parseJson, answer ' + answer);
        }
    }

    // ---------------- Search (Srimathi) ----------------

    @isTest
    static void searchAiCallIsTheSame() {
        for (String answer : new List<String>{ '{"soql":"SELECT Id FROM Opportunity LIMIT 5"}', '', null }) {
            DataAskService.mockResponse = answer;
            cfg().sharedServicesSearch = false;
            String a1 = new AskData().safe();
            cfg().sharedServicesSearch = true;
            String a2 = new AskData().safe();
            cfg().sharedServicesSearch = false;
            System.assertEquals(a1, a2, 'ask data, answer ' + answer);
        }
    }

    // ---------------- switches ----------------

    @isTest
    static void switchesFollowTheSetting() {
        IntakeRouter.cachedSettings = null;
        Intake_Setting__mdt rec = Intake_Setting__mdt.getInstance('Default');
        IntakeRouter.Settings s = IntakeRouter.getSettings();
        System.assertEquals(rec != null && rec.Shared_Services_Creation__c == true, s.sharedServicesCreation);
        System.assertEquals(rec != null && rec.Shared_Services_WhatsApp__c == true, s.sharedServicesWhatsApp);
        System.assertEquals(rec != null && rec.Shared_Services_Matching__c == true, s.sharedServicesMatching);
        System.assertEquals(rec != null && rec.Shared_Services_Search__c == true, s.sharedServicesSearch);
    }
}