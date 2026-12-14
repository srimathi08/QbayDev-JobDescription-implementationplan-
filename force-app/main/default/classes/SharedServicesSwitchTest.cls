/**
 * P12 Shared Apex Services. 07-12-2026: proved old code = shared services, area by area, behind switches.
 * 08-12-2026: the switches are retired and every area always uses AiService / FileTextService. These tests pin
 * the results and error messages the previous code gave, so any change in behaviour is caught.
 */
@isTest
private class SharedServicesSwitchTest {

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
    static void resumeAndJdPromptsGiveThePreviousAnswers() {
        Service__c s = new Service__c(Name = 'jd.pdf', Source_Channel__c = 'UI Upload', Status__c = 'New');
        insert s;
        String answer = '{"documentType":"Resume","resumes":[]}';
        CandidateCreationPrompt.mockResponse = answer;
        JobDescriptionCreationPrompt.mockResponse = answer;
        System.assertEquals('OK: ' + answer, new ResumePrompt('069000000000001AAA').safe());
        System.assertEquals('OK: ' + answer, new JdPrompt(s.Id).safe());
        for (String blank : new List<String>{ '', ' ' }) {
            CandidateCreationPrompt.mockResponse = blank;
            JobDescriptionCreationPrompt.mockResponse = blank;
            System.assertEquals('ERROR System.CalloutException: The resume prompt returned an empty response.',
                new ResumePrompt('069000000000001AAA').safe());
            System.assertEquals('ERROR System.CalloutException: The JD prompt returned an empty response.', new JdPrompt(s.Id).safe());
        }
        // no mock in tests: nothing is called (as before)
        CandidateCreationPrompt.mockResponse = null;
        JobDescriptionCreationPrompt.mockResponse = null;
        System.assertEquals('OK: null', new ResumePrompt('069000000000001AAA').safe());
        System.assertEquals('OK: null', new JdPrompt(s.Id).safe());
    }

    @isTest
    static void lockedPdfCheckInIntakeProcessor() {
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
                // same answer as the previous check (IntakeFileCheck)
                System.assertEquals(IntakeFileCheck.isLockedPdf(cv), IntakeProcessor.lockedAndUnread(cv, raw), cv.Title + ' / ' + raw);
            }
        }
    }

    @isTest
    static void intakeProcessorTextCopy() {
        // IntakeProcessor's copy: file title printed in the PDF, no loop guard, 50 characters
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
    static void matchingAiCallsAndJson() {
        String answer = '```json\n{"score": 88, "strengths": "Apex", "gaps": "SOQL"}\n```';
        JobMatchJob.mockResponse = answer;
        LinkedInScoreJob.mockCompare = answer;
        System.assertEquals('OK: ' + answer, new JobFit().safe());
        System.assertEquals('OK: ' + answer, new LinkedInCall().safe());
        System.assertEquals('{"score": 88, "strengths": "Apex", "gaps": "SOQL"}', JobMatchJob.cleanJson(answer));
        System.assertEquals(88, (Integer) LinkedInScoreJob.parseJson(answer).get('score'));
        System.assertEquals('not json', JobMatchJob.cleanJson('not json'));
        System.assertEquals('', JobMatchJob.cleanJson(null));
        for (String blank : new List<String>{ '', null }) {
            JobMatchJob.mockResponse = blank;
            LinkedInScoreJob.mockCompare = blank;
            System.assertEquals('ERROR System.CalloutException: The AI returned an empty answer.', new JobFit().safe());
            System.assertEquals('ERROR System.CalloutException: The AI returned an empty answer.', new LinkedInCall().safe());
        }
        try {
            LinkedInScoreJob.parseJson('not json');
            System.assert(false, 'expected a JSON error');
        } catch (JSONException e) {
            System.assert(true);
        }
    }

    // ---------------- Search (Srimathi) ----------------

    @isTest
    static void searchAiCall() {
        String answer = '{"soql":"SELECT Id FROM Opportunity LIMIT 5"}';
        DataAskService.mockResponse = answer;
        System.assertEquals('OK: ' + answer, new AskData().safe());
        for (String blank : new List<String>{ '', null }) {
            DataAskService.mockResponse = blank;
            System.assertEquals('ERROR System.CalloutException: The AI returned an empty answer.', new AskData().safe());
        }
    }
}