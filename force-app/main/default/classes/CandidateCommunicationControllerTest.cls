@IsTest
private class CandidateCommunicationControllerTest {

    private class MockWhatsAppSuccess implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            if (req.getMethod() == 'GET') {
                res.setBody('{"data":[{"name":"interview_invitation","language":"en_US","status":"APPROVED","category":"UTILITY","components":[{"type":"BODY","text":"Hi {{1}}, interview for {{2}} on {{3}} at {{4}}."}]}]}');
            } else {
                res.setBody('{"messaging_product":"whatsapp","contacts":[{"input":"919876543210","wa_id":"919876543210"}],"messages":[{"id":"wamid.HBgMOTE5ODc2NTQzMjEwFQIA"}]}');
            }
            return res;
        }
    }

    private class MockWhatsAppFailure implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            if (req.getMethod() == 'GET') {
                res.setStatusCode(200);
                res.setBody('{"data":[]}');
            } else {
                res.setStatusCode(400);
                res.setBody('{"error":{"message":"Template does not exist or is not approved","code":132001}}');
            }
            return res;
        }
    }

    private static User createAuthorizedRecruiter() {
        String uniq = String.valueOf(Datetime.now().getTime()) + Math.abs(Crypto.getRandomInteger());
        User u = new User(
            FirstName = 'Test',
            LastName = 'Recruiter',
            Alias = 'trec',
            Email = 'recruiter.' + uniq + '@quadrobay.com',
            Username = 'recruiter.' + uniq + '@quadrobay.com.test',
            ProfileId = UserInfo.getProfileId(),
            TimeZoneSidKey = 'Asia/Kolkata',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        insert u;

        PermissionSet ps = [
            SELECT Id FROM PermissionSet
            WHERE Name = 'Candidate_Communication_Center_Access'
            LIMIT 1
        ];
        insert new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = ps.Id);
        return u;
    }

    private static Account createCandidate(String name, String email, String phone, Boolean waOptIn, Boolean emailOptOut) {
        Id rtId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Account a = new Account(
            Name = name,
            RecordTypeId = rtId,
            Personal_Email__c = email,
            Phone = phone,
            Designation__c = 'Salesforce Developer',
            WhatsApp_Opt_In__c = waOptIn,
            Email_Opt_Out__c = emailOptOut
        );
        insert a;
        return a;
    }

    @IsTest
    static void testContextAndCandidateIsolation() {
        User recruiter = createAuthorizedRecruiter();
        System.runAs(recruiter) {
            Account candA = createCandidate('Aarav Sharma', 'aarav@example.com', '+91 9876543210', true, false);
            Account candB = createCandidate('Diya Nair', 'diya@example.com', '+91 9876500000', false, false);

            ContentVersion cv = new ContentVersion(
                Title = 'Aarav_Resume',
                PathOnClient = 'Aarav_Resume.pdf',
                VersionData = Blob.valueOf('PDF content'),
                FirstPublishLocationId = candA.Id
            );
            insert cv;
            Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :cv.Id].ContentDocumentId;

            CandidateCommunicationController.EmailRequestPayload emailPayload = new CandidateCommunicationController.EmailRequestPayload();
            emailPayload.accountId = candA.Id;
            emailPayload.recipientEmail = 'aarav@example.com';
            emailPayload.subject = 'Interview for {!Job_Role}';
            emailPayload.body = 'Hi {!First_Name}, please review attached file.';
            emailPayload.templateName = 'Interview Invitation';
            emailPayload.attachmentIds = new List<Id>{ docId };
            emailPayload.clientSubmissionKey = 'SUB-EMAIL-1';

            Test.startTest();
            Test.setMock(HttpCalloutMock.class, new MockWhatsAppSuccess());
            CandidateCommunicationController.CommunicationContext ctxAInitial =
                CandidateCommunicationController.getCommunicationContext(candA.Id);
            CandidateCommunicationController.SendOutcome emailRes =
                CandidateCommunicationController.sendEmailCommunication(JSON.serialize(emailPayload));
            List<CandidateCommunicationController.HistoryItem> histA =
                CandidateCommunicationController.getCommunicationHistory(candA.Id);
            List<CandidateCommunicationController.HistoryItem> histB =
                CandidateCommunicationController.getCommunicationHistory(candB.Id);
            Test.stopTest();

            System.assertEquals(true, emailRes.success);
            System.assertEquals('Sent', emailRes.status);
            System.assertEquals('aarav@example.com', ctxAInitial.candidateEmail);
            System.assertEquals('+91', ctxAInitial.countryCode);
            System.assertEquals(true, ctxAInitial.whatsappAvailable);
            System.assertEquals(1, ctxAInitial.availableFiles.size());
            System.assertEquals(1, histA.size(), 'Candidate A must see its email log');
            System.assertEquals(0, histB.size(), 'Candidate B must never see Candidate A history');
        }
    }

    private static void seedWhatsAppSetting() {
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
            WhatsApp_Enabled__c = true,
            Graph_API_Version__c = 'v21.0',
            Phone_Number_Id__c = 'TEST_PHONE_123',
            WABA_Id__c = 'TEST_WABA_123',
            Access_Token__c = 'TEST_TOKEN_ABC',
            Display_Phone_Number__c = '+1 555 000 0000'
        );
    }

    @IsTest
    static void testWhatsAppTemplateSendSuccess() {
        seedWhatsAppSetting();
        User recruiter = createAuthorizedRecruiter();
        System.runAs(recruiter) {
            Account cand = createCandidate('Priya Menon', 'priya@example.com', '+91 9811122233', true, false);

            CandidateCommunicationController.WhatsAppRequestPayload waReq = new CandidateCommunicationController.WhatsAppRequestPayload();
            waReq.accountId = cand.Id;
            waReq.templateName = 'interview_invitation';
            waReq.templateLabel = 'Interview Invitation';
            waReq.languageCode = 'en_US';
            waReq.previewBody = 'Hi Priya, interview for Salesforce Developer on 05 Dec at 10:00 AM.';
            waReq.bodyParameters = new List<String>{ 'Priya', 'Salesforce Developer', '05 Dec', '10:00 AM' };
            waReq.clientSubmissionKey = 'SUB-WA-1';

            Test.startTest();
            Test.setMock(HttpCalloutMock.class, new MockWhatsAppSuccess());
            CandidateCommunicationController.SendOutcome okRes =
                CandidateCommunicationController.sendWhatsAppCommunication(JSON.serialize(waReq));
            Test.stopTest();

            System.assertEquals(true, okRes.success);
            System.assertEquals('Sent', okRes.status);
            System.assertEquals('wamid.HBgMOTE5ODc2NTQzMjEwFQIA', okRes.providerMessageId);
        }
    }

    @IsTest
    static void testWhatsAppTemplateSendFailure() {
        seedWhatsAppSetting();
        User recruiter = createAuthorizedRecruiter();
        System.runAs(recruiter) {
            Account cand = createCandidate('Priya Menon', 'priya@example.com', '+91 9811122233', true, false);

            CandidateCommunicationController.WhatsAppRequestPayload waReq = new CandidateCommunicationController.WhatsAppRequestPayload();
            waReq.accountId = cand.Id;
            waReq.templateName = 'interview_invitation';
            waReq.templateLabel = 'Interview Invitation';
            waReq.languageCode = 'en_US';
            waReq.previewBody = 'Hi Priya, interview for Salesforce Developer on 05 Dec at 10:00 AM.';
            waReq.bodyParameters = new List<String>{ 'Priya', 'Salesforce Developer', '05 Dec', '10:00 AM' };
            waReq.clientSubmissionKey = 'SUB-WA-2';

            Test.startTest();
            Test.setMock(HttpCalloutMock.class, new MockWhatsAppFailure());
            CandidateCommunicationController.SendOutcome failRes =
                CandidateCommunicationController.sendWhatsAppCommunication(JSON.serialize(waReq));
            Test.stopTest();

            System.assertEquals(false, failRes.success);
            System.assertEquals('Failed', failRes.status);
            System.assert(failRes.message.contains('Template does not exist'), 'Expected provider error detail');
        }
    }

    @IsTest
    static void testValidationOptInAndDuplicateGuards() {
        User recruiter = createAuthorizedRecruiter();
        System.runAs(recruiter) {
            CandidateCommunicationController.testEditRecipientOverride = false;

            Account noOptIn = createCandidate('Kiran Rao', 'kiran@example.com', '9876543210', false, false);
            Account optedOut = createCandidate('Meera Das', 'meera@example.com', '+91 9876543299', true, true);

            // Missing WhatsApp Opt-In
            CandidateCommunicationController.WhatsAppRequestPayload waReq = new CandidateCommunicationController.WhatsAppRequestPayload();
            waReq.accountId = noOptIn.Id;
            waReq.templateName = 'candidate_introduction';
            waReq.bodyParameters = new List<String>{ 'Kiran', 'Recruiter', 'Role' };
            waReq.clientSubmissionKey = 'SUB-DUP-1';

            Boolean caughtOptIn = false;
            try {
                CandidateCommunicationController.sendWhatsAppCommunication(JSON.serialize(waReq));
            } catch (AuraHandledException e) {
                caughtOptIn = true;
            }
            System.assertEquals(true, caughtOptIn, 'Must block WhatsApp when Opt-In is false');

            // Email Opt-Out
            CandidateCommunicationController.EmailRequestPayload emailOptOutReq = new CandidateCommunicationController.EmailRequestPayload();
            emailOptOutReq.accountId = optedOut.Id;
            emailOptOutReq.recipientEmail = 'meera@example.com';
            emailOptOutReq.subject = 'Hello';
            emailOptOutReq.body = 'Body';
            emailOptOutReq.clientSubmissionKey = 'SUB-OPT-OUT';

            Boolean caughtOptOut = false;
            try {
                CandidateCommunicationController.sendEmailCommunication(JSON.serialize(emailOptOutReq));
            } catch (AuraHandledException e) {
                caughtOptOut = true;
            }
            System.assertEquals(true, caughtOptOut, 'Must block Email when Email Opt-Out is true');

            // Unauthorized recipient override
            CandidateCommunicationController.EmailRequestPayload badMerge = new CandidateCommunicationController.EmailRequestPayload();
            badMerge.accountId = noOptIn.Id;
            badMerge.recipientEmail = 'other@example.com';
            badMerge.subject = 'Hi';
            badMerge.body = 'Date {!Interview_Date}';
            badMerge.clientSubmissionKey = 'SUB-OVERRIDE';

            Boolean caughtOverride = false;
            try {
                CandidateCommunicationController.sendEmailCommunication(JSON.serialize(badMerge));
            } catch (AuraHandledException e) {
                caughtOverride = true;
            }
            System.assertEquals(true, caughtOverride, 'Must block unauthorized recipient override');

            // Unresolved merge field
            badMerge.recipientEmail = 'kiran@example.com';
            Boolean caughtMerge = false;
            try {
                CandidateCommunicationController.sendEmailCommunication(JSON.serialize(badMerge));
            } catch (AuraHandledException e) {
                caughtMerge = true;
            }
            System.assertEquals(true, caughtMerge, 'Must block unresolved merge tokens');

            // Duplicate submission guard
            badMerge.body = 'Clean body';
            badMerge.clientSubmissionKey = 'SUB-ONCE';
            CandidateCommunicationController.sendEmailCommunication(JSON.serialize(badMerge));
            Boolean caughtDup = false;
            try {
                CandidateCommunicationController.sendEmailCommunication(JSON.serialize(badMerge));
            } catch (AuraHandledException e) {
                caughtDup = true;
            }
            System.assertEquals(true, caughtDup, 'Must block duplicate Client_Submission_Key__c');
        }
    }

    @IsTest
    static void testUnauthorizedAndExternalUserBlocked() {
        User recruiter = createAuthorizedRecruiter();
        System.runAs(recruiter) {
            Account cand = createCandidate('Vikram S', 'vikram@example.com', '+91 9998887776', true, false);

            CandidateCommunicationController.testSendPermissionOverride = false;
            CandidateCommunicationController.EmailRequestPayload req = new CandidateCommunicationController.EmailRequestPayload();
            req.accountId = cand.Id;
            req.recipientEmail = 'vikram@example.com';
            req.subject = 'Sub';
            req.body = 'Body';
            req.clientSubmissionKey = 'SUB-UNAUTH';

            Boolean blockedSend = false;
            try {
                CandidateCommunicationController.sendEmailCommunication(JSON.serialize(req));
            } catch (AuraHandledException e) {
                blockedSend = true;
            }
            System.assertEquals(true, blockedSend, 'Users without send permission must be blocked');

            CandidateCommunicationController.testUserTypeOverride = 'CspLitePortal';
            Boolean blockedExternal = false;
            try {
                CandidateCommunicationController.getCommunicationContext(cand.Id);
            } catch (AuraHandledException e) {
                blockedExternal = true;
            }
            System.assertEquals(true, blockedExternal, 'External portal users must be blocked');
        }
    }

    @IsTest
    static void testWhatsAppAndEmailServiceEdgeCases() {
        // Phone parsing variants
        System.assertEquals(false, CandidateWhatsAppService.parsePhone(null).isValid);
        System.assertEquals(false, CandidateWhatsAppService.parsePhone('12345').isValid);
        System.assertEquals(false, CandidateWhatsAppService.parsePhone('9876543210').isValid);
        CandidateWhatsAppService.PhoneInfo usPhone = CandidateWhatsAppService.parsePhone('+1 415 555 0199');
        System.assertEquals(true, usPhone.isValid);
        System.assertEquals('+1', usPhone.countryCode);
        CandidateWhatsAppService.PhoneInfo intlPrefix = CandidateWhatsAppService.parsePhone('00919876543210');
        System.assertEquals(true, intlPrefix.isValid);

        // Template preview helper
        System.assertEquals(
            'Hi Aarav, welcome!',
            CandidateWhatsAppService.renderTemplatePreview('Hi {{1}}, welcome!', new List<String>{ 'Aarav' })
        );

        // Meta template listing & disabled/missing config branches
        CandidateWhatsAppService.WhatsAppConfig cfg = new CandidateWhatsAppService.WhatsAppConfig();
        cfg.enabled = true;
        cfg.apiVersion = 'v20.0';
        cfg.phoneNumberId = '105666505595426';
        cfg.wabaId = '1013077571894313';
        cfg.accessToken = 'test-token';
        CandidateWhatsAppService.testConfigOverride = cfg;

        Test.startTest();
        Test.setMock(HttpCalloutMock.class, new MockWhatsAppSuccess());
        List<CandidateWhatsAppService.TemplateOption> approved = CandidateWhatsAppService.getApprovedTemplates();
        System.assertEquals(1, approved.size());
        System.assertEquals(true, approved[0].approvedInMeta);
        System.assertEquals(4, approved[0].parameterCount);

        // Blank parameter validation
        CandidateWhatsAppService.WhatsAppSendResult missingParam =
            CandidateWhatsAppService.sendApprovedTemplate('919876543210', 'interview_invitation', 'en_US', new List<String>{ '' });
        System.assertEquals(false, missingParam.success);

        // Disabled config
        cfg.enabled = false;
        CandidateWhatsAppService.WhatsAppSendResult disabledRes =
            CandidateWhatsAppService.sendApprovedTemplate('919876543210', 'interview_invitation', 'en_US', new List<String>{ 'Aarav' });
        System.assertEquals(false, disabledRes.success);
        CandidateWhatsAppService.testConfigOverride = null;
        Test.stopTest();

        // Email service edge validation
        System.assertEquals(false, CandidateEmailService.sendCandidateEmail(null).success);
        CandidateEmailService.EmailSendRequest badReq = new CandidateEmailService.EmailSendRequest();
        badReq.recipientEmail = 'invalid-email';
        System.assertEquals(false, CandidateEmailService.sendCandidateEmail(badReq).success);
        badReq.recipientEmail = 'valid@example.com';
        System.assertEquals(false, CandidateEmailService.sendCandidateEmail(badReq).success);
    }
}