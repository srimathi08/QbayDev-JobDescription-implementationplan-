@IsTest
public class WhatsAppWebhook_Test {

    private static final String AUTH_PHONE = '919999000111';
    private static final String AUTH_LANDLINE_PHONE = '919999000444';
    private static final String INACTIVE_USER_PHONE = '919999000555';
    private static final String UNAUTH_PHONE = '919999000222';
    private static final String EXTERNAL_DOMAIN_PHONE = '919999000333';
    private static final String TEST_APP_SECRET = 'test_webhook_secret_key';
    private static final String TEST_VERIFY_TOKEN = 'test_webhook_verify_token';

    private static void ensureTestSettings() {
        if (WhatsAppUtils.cachedSetting == null) {
            WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
                WhatsApp_Enabled__c = true,
                Send_Receipt_Reply__c = true,
                Send_Final_Reply__c = true,
                Send_Welcome_Menu__c = true,
                Send_Welcome_Image__c = true,
                App_Secret__c = TEST_APP_SECRET,
                Verify_Token__c = TEST_VERIFY_TOKEN,
                Phone_Number_Id__c = 'TEST_PHONE_ID',
                Access_Token__c = 'TEST_ACCESS_TOKEN',
                Graph_API_Version__c = 'v21.0'
            );
            return;
        }
        if (String.isBlank(WhatsAppUtils.cachedSetting.App_Secret__c)) {
            WhatsAppUtils.cachedSetting.App_Secret__c = TEST_APP_SECRET;
        }
        if (String.isBlank(WhatsAppUtils.cachedSetting.Verify_Token__c)) {
            WhatsAppUtils.cachedSetting.Verify_Token__c = TEST_VERIFY_TOKEN;
        }
        if (String.isBlank(WhatsAppUtils.cachedSetting.Phone_Number_Id__c)) {
            WhatsAppUtils.cachedSetting.Phone_Number_Id__c = 'TEST_PHONE_ID';
        }
        if (String.isBlank(WhatsAppUtils.cachedSetting.Access_Token__c)) {
            WhatsAppUtils.cachedSetting.Access_Token__c = 'TEST_ACCESS_TOKEN';
        }
    }

    @TestSetup
    static void setupUsers() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        String suffix = String.valueOf(Crypto.getRandomInteger()).replace('-', '');

        List<User> testUsers = new List<User>{
            new User(
                FirstName = 'WA',
                LastName = 'Recruiter',
                Alias = 'warec',
                Email = 'wa.recruiter.' + suffix + '@quadrobay.com',
                Username = 'wa.recruiter.' + suffix + '@quadrobay.com.test',
                MobilePhone = '+91 99990 00111',
                ProfileId = p.Id,
                TimeZoneSidKey = 'Asia/Kolkata',
                LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'en_US',
                IsActive = true
            ),
            new User(
                FirstName = 'WA',
                LastName = 'PhoneUser',
                Alias = 'waphn',
                Email = 'wa.phone.' + suffix + '@quadrobay.com',
                Username = 'wa.phone.' + suffix + '@quadrobay.com.test',
                Phone = '+91-99990-00444',
                ProfileId = p.Id,
                TimeZoneSidKey = 'Asia/Kolkata',
                LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'en_US',
                IsActive = true
            ),
            new User(
                FirstName = 'WA',
                LastName = 'Inactive',
                Alias = 'wainc',
                Email = 'wa.inactive.' + suffix + '@quadrobay.com',
                Username = 'wa.inactive.' + suffix + '@quadrobay.com.test',
                MobilePhone = '9999000555',
                ProfileId = p.Id,
                TimeZoneSidKey = 'Asia/Kolkata',
                LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'en_US',
                IsActive = false
            ),
            new User(
                FirstName = 'WA',
                LastName = 'External',
                Alias = 'waext',
                Email = 'wa.external.' + suffix + '@gmail.com',
                Username = 'wa.external.' + suffix + '@gmail.com.test',
                MobilePhone = '9999000333',
                ProfileId = p.Id,
                TimeZoneSidKey = 'Asia/Kolkata',
                LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8',
                LanguageLocaleKey = 'en_US',
                IsActive = true
            )
        };
        insert testUsers;
    }

    private static User getAuthorizedUser() {
        return [SELECT Id, Email, MobilePhone FROM User WHERE Alias = 'warec' LIMIT 1];
    }

    private static void initContext(String method, String body, Map<String, String> headers) {
        ensureTestSettings();
        RestRequest req = new RestRequest();
        RestResponse res = new RestResponse();
        req.requestURI = '/services/apexrest/whatsapp/webhooks/v1';
        req.httpMethod = method;
        if (body != null) req.requestBody = Blob.valueOf(body);
        if (headers != null) req.headers.putAll(headers);
        RestContext.request = req;
        RestContext.response = res;
    }

    private static String signBody(String body) {
        ensureTestSettings();
        String secret = WhatsAppUtils.resolveAppSecret();
        Blob mac = Crypto.generateMac('hmacSHA256', Blob.valueOf(body), Blob.valueOf(secret));
        return 'sha256=' + EncodingUtil.convertToHex(mac);
    }

    @IsTest
    static void test_doGet_success() {
        ensureTestSettings();
        RestRequest req = new RestRequest();
        RestResponse res = new RestResponse();
        req.httpMethod = 'GET';
        req.params.put('hub.verify_token', TEST_VERIFY_TOKEN);
        req.params.put('hub.challenge', '1234');
        RestContext.request = req;
        RestContext.response = res;

        Test.startTest();
        WhatsAppWebhook.doGet();
        Test.stopTest();

        System.assertEquals(200, res.statusCode);
        System.assertEquals('1234', res.responseBody.toString());
    }

    @IsTest
    static void test_doGet_invalid() {
        RestRequest req = new RestRequest();
        RestResponse res = new RestResponse();
        req.httpMethod = 'GET';
        req.params.put('hub.verify_token', 'INVALID');
        req.params.put('hub.challenge', 'ignored');
        RestContext.request = req;
        RestContext.response = res;

        Test.startTest();
        WhatsAppWebhook.doGet();
        Test.stopTest();

        System.assertEquals(403, res.statusCode);
        System.assertEquals(null, res.responseBody);
    }

    @IsTest
    static void test_doPost_unregisteredAndNonQuadrobayUsersBlocked() {
        String bodyUnreg = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.UNREG1","from":"' + UNAUTH_PHONE
            + '","type":"document","document":{"id":"doc1","mime_type":"application/pdf","filename":"resume.pdf"}}]}}]}]}';
        String bodyExtDomain = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.EXT1","from":"' + EXTERNAL_DOMAIN_PHONE
            + '","type":"document","document":{"id":"doc2","mime_type":"application/pdf","filename":"resume.pdf"}}]}}]}]}';

        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());
        Test.startTest();
        initContext('POST', bodyUnreg, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(bodyUnreg) });
        WhatsAppWebhook.doPost();
        initContext('POST', bodyExtDomain, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(bodyExtDomain) });
        WhatsAppWebhook.doPost();
        Test.stopTest();

        System.assertEquals(200, RestContext.response.statusCode);
        System.assertEquals(0, [SELECT COUNT() FROM Service__c], 'Unauthorized senders must not create Service__c');
    }

    @IsTest
    static void test_doPost_shortTextMessageIsRejected() {
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
            WhatsApp_Enabled__c = true,
            Send_Receipt_Reply__c = true,
            Send_Final_Reply__c = true,
            Send_Welcome_Menu__c = false
        );
        String body = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.TEXT1","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"Hello"}}],"contacts":[{"wa_id":"' + AUTH_PHONE + '"}]}}]}]}';

        initContext('POST', body, new Map<String, String>{ 'x-hub-signature-256' => signBody(body) });
        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());

        Test.startTest();
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals(200, RestContext.response.statusCode);
        User authUser = getAuthorizedUser();
        Service__c svc = [
            SELECT OwnerId, emailfrom__c, Email_Body__c, Whatsapp__c, whatsappfrom__c, Source_Channel__c, Status__c, Detected_Type__c
            FROM Service__c LIMIT 1
        ];
        System.assertEquals(authUser.Id, svc.OwnerId);
        System.assertEquals(authUser.Email, svc.emailfrom__c);
        System.assertEquals(AUTH_PHONE, svc.whatsappfrom__c);
        System.assertEquals('Hello', svc.Email_Body__c);
        System.assertEquals(false, svc.Whatsapp__c);
        System.assertEquals('WhatsApp', svc.Source_Channel__c);
        System.assertEquals('Rejected', svc.Status__c);
        System.assertEquals('Other', svc.Detected_Type__c);
    }

    @IsTest
    static void test_doPost_longTextMessageIsRoutedViaPlatformEvent() {
        String longJd = 'Role: Senior Salesforce Developer. Location: Chennai. Client: Acme Corp. '.repeat(6);
        String body = JSON.serialize(new Map<String, Object>{
            'entry' => new List<Object>{
                new Map<String, Object>{
                    'changes' => new List<Object>{
                        new Map<String, Object>{
                            'value' => new Map<String, Object>{
                                'messages' => new List<Object>{
                                    new Map<String, Object>{
                                        'id' => 'wamid.LONG1',
                                        'from' => AUTH_PHONE,
                                        'type' => 'text',
                                        'text' => new Map<String, Object>{ 'body' => longJd }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        });

        IntakeRouter.mockResponse = '{"documentType":"Job Description","confidence":0.95,"reason":"Hiring requirement"}';
        initContext('POST', body, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(body) });
        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());

        Test.startTest();
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals(200, RestContext.response.statusCode);
        Service__c svc = [
            SELECT Status__c, Requested_Type__c, Detected_Type__c, File_Checksum__c, Whatsapp__c
            FROM Service__c LIMIT 1
        ];
        System.assertNotEquals(null, svc.File_Checksum__c);
        System.assertEquals(false, svc.Whatsapp__c);
        System.assertEquals('Queued', svc.Status__c);
        System.assertEquals('Job Description', svc.Requested_Type__c);
    }

    @IsTest
    static void test_doPost_invalidSignature() {
        initContext('POST', '{"entry":[]}', new Map<String, String>{ 'X-Hub-Signature-256' => 'invalid' });

        Test.startTest();
        WhatsAppWebhook.doPost();
        Test.stopTest();

        System.assertEquals(401, RestContext.response.statusCode);
    }

    @IsTest
    static void test_doPost_imageAndUnsupportedDocAreRejected() {
        String imgBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.IMG1","from":"' + AUTH_PHONE
            + '","type":"image","image":{"id":"img1","mime_type":"image/jpeg"}}]}}]}]}';
        String badImgBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.IMG2","from":"' + AUTH_PHONE
            + '","type":"image","image":{"id":"img2","mime_type":"image/gif"}}]}}]}]}';
        String docBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.OLD1","from":"' + AUTH_PHONE
            + '","type":"document","document":{"id":"docOld","mime_type":"application/msword","filename":"legacy.doc"}}]}}]}]}';

        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());
        Test.startTest();
        initContext('POST', imgBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(imgBody) });
        WhatsAppWebhook.doPost();
        initContext('POST', badImgBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(badImgBody) });
        WhatsAppWebhook.doPost();
        initContext('POST', docBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(docBody) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        List<Service__c> svcs = [SELECT Name, Status__c, Detected_Type__c FROM Service__c ORDER BY CreatedDate ASC];
        System.assertEquals(3, svcs.size());
        System.assertNotEquals('Rejected', svcs[0].Status__c, 'JPG image should be accepted for intake');
        System.assertEquals('Rejected', svcs[1].Status__c);
        System.assertEquals('Other', svcs[1].Detected_Type__c);
        System.assertEquals('Rejected', svcs[2].Status__c);
        System.assertEquals('Other', svcs[2].Detected_Type__c);
    }

    @IsTest
    static void test_doPost_pdfResumeOwnedByInternalUserAndDownloadedAsync() {
        String body = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DOC1","from":"' + AUTH_PHONE
            + '","type":"document","document":{"id":"doc1","mime_type":"application/pdf","filename":"resume.pdf"}}],"contacts":[{"wa_id":"' + AUTH_PHONE + '"}]}}]}]}';

        initContext('POST', body, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(body) });
        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());

        Test.startTest();
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        User authUser = getAuthorizedUser();
        Service__c svc = [
            SELECT Id, Name, OwnerId, emailfrom__c, Status__c, File_Checksum__c, Whatsapp__c, Source_Channel__c
            FROM Service__c LIMIT 1
        ];
        System.assertEquals('resume.pdf', svc.Name);
        System.assertEquals(authUser.Id, svc.OwnerId);
        System.assertEquals(authUser.Email, svc.emailfrom__c);
        System.assertEquals('WhatsApp', svc.Source_Channel__c);
        System.assertEquals(false, svc.Whatsapp__c);
        System.assertEquals('New', svc.Status__c);
        System.assertNotEquals(null, svc.File_Checksum__c, 'Async downloader should attach file and set checksum');
        System.assertEquals(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :svc.Id]);
    }

    @IsTest
    static void test_mediaDownloadQueueable_rejectsOverMaxMb() {
        Service__c svc = new Service__c(
            Name = 'huge_resume.pdf',
            Source_Channel__c = 'WhatsApp',
            Status__c = 'New',
            whatsappfrom__c = AUTH_PHONE
        );
        insert svc;

        Long elevenMb = 11L * 1024L * 1024L;
        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout(elevenMb));

        Test.startTest();
        System.enqueueJob(new WhatsAppMediaDownloadQueueable(svc.Id, 'docBig', 'huge_resume.pdf'));
        Test.stopTest();

        Service__c updated = [
            SELECT Status__c, Detected_Type__c, Status_Message__c, Acknowledged__c
            FROM Service__c WHERE Id = :svc.Id
        ];
        System.assertEquals('Rejected', updated.Status__c);
        System.assertEquals('Other', updated.Detected_Type__c);
        System.assert(updated.Status_Message__c.contains('10 MB'), updated.Status_Message__c);
        System.assertEquals(true, updated.Acknowledged__c);
        System.assertEquals(0, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :svc.Id]);
    }

    @IsTest
    static void test_mediaDownloadQueueable_rejectsEmptyFile() {
        Service__c svc = new Service__c(
            Name = 'empty.pdf',
            Source_Channel__c = 'WhatsApp',
            Status__c = 'New',
            whatsappfrom__c = AUTH_PHONE
        );
        insert svc;

        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout(0L));

        Test.startTest();
        System.enqueueJob(new WhatsAppMediaDownloadQueueable(svc.Id, 'docEmpty', 'empty.pdf'));
        Test.stopTest();

        Service__c updated = [
            SELECT Status__c, Detected_Type__c, Status_Message__c
            FROM Service__c WHERE Id = :svc.Id
        ];
        System.assertEquals('Rejected', updated.Status__c);
        System.assertEquals('Other', updated.Detected_Type__c);
        System.assert(updated.Status_Message__c.contains('empty'), updated.Status_Message__c);
    }

    @IsTest
    static void test_doPost_openModeAllowsExternalWhenSettingDisabled() {
        IntakeRouter.cachedSettings = null;
        IntakeRouter.Settings cfg = IntakeRouter.getSettings();
        cfg.restrictWhatsAppToInternal = false;

        String body = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.OPEN1","from":"' + UNAUTH_PHONE
            + '","type":"document","document":{"id":"docOpen","mime_type":"application/vnd.openxmlformats-officedocument.wordprocessingml.document","filename":"Java_JD.docx"}}]}}]}]}';

        initContext('POST', body, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(body) });
        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());

        Test.startTest();
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        Service__c svc = [SELECT Name, Status__c, File_Checksum__c FROM Service__c LIMIT 1];
        System.assertEquals('Java_JD.docx', svc.Name);
        System.assertEquals('New', svc.Status__c);
        System.assertNotEquals(null, svc.File_Checksum__c);
    }

    @IsTest
    static void test_doPost_statusAndDuplicate() {
        String statusBody = '{"entry":[{"changes":[{"value":{"statuses":[{"id":"wamid.S1","status":"delivered"}]}}]}]}';
        initContext('POST', statusBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(statusBody) });
        WhatsAppWebhook.doPost();
        System.assertEquals(200, RestContext.response.statusCode);
        System.assertEquals(0, [SELECT COUNT() FROM Service__c]);

        String msgBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DUP1","from":"' + AUTH_PHONE
            + '","type":"document","document":{"id":"docDup","mime_type":"application/pdf","filename":"cv.pdf"}}]}}]}]}';
        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());
        Test.startTest();
        initContext('POST', msgBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(msgBody) });
        WhatsAppWebhook.doPost();
        initContext('POST', msgBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(msgBody) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals(1, [SELECT COUNT() FROM Service__c]);
    }

    @IsTest
    static void test_onServiceAfterUpdate_sendsFinalAck() {
        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Account cand = new Account(Name = 'Priya Kumar', RecordTypeId = candRt);
        insert cand;

        Service__c svc = new Service__c(
            Name = 'priya.pdf',
            Source_Channel__c = 'WhatsApp',
            Status__c = 'Queued',
            whatsappfrom__c = AUTH_PHONE,
            Acknowledged__c = false
        );
        insert svc;

        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());
        Test.startTest();
        svc.Status__c = 'Completed';
        svc.Detected_Type__c = 'Resume';
        svc.Account__c = cand.Id;
        update svc;
        Test.stopTest();

        Service__c updated = [SELECT Acknowledged__c FROM Service__c WHERE Id = :svc.Id];
        System.assertEquals(true, updated.Acknowledged__c);

        Service__c queried = [
            SELECT Name, Status__c, Status_Message__c, Detected_Type__c,
                   Account__c, Account__r.Name, Opportunity__c, Opportunity__r.Name
            FROM Service__c WHERE Id = :svc.Id
        ];
        queried.Status_Message__c = 'Created candidate Priya Kumar.';
        String resumeMsg = WhatsAppWebhook.buildFinalSummary(queried, 'https://example.my.salesforce.com');
        System.assert(!resumeMsg.contains('OK:'), resumeMsg);
        System.assert(!resumeMsg.contains('Created candidate '), resumeMsg);
        System.assert(resumeMsg.contains('\nCreated Candidate: Priya Kumar - https://example.my.salesforce.com/' + cand.Id), resumeMsg);
        System.assert(resumeMsg.endsWith(WhatsAppWebhook.DEFAULT_FINAL_FOOTER), resumeMsg);
        System.assert(!resumeMsg.contains('Please do not reply'), resumeMsg);
        System.assert(!resumeMsg.contains('Intake record:'), resumeMsg);

        queried.Status__c = 'Duplicate';
        queried.Status_Message__c = 'This exact file was already uploaded.';
        String dupMsg = WhatsAppWebhook.buildFinalSummary(queried, 'https://example.my.salesforce.com');
        System.assert(!dupMsg.contains('ALREADY EXISTS:'), dupMsg);
        System.assert(dupMsg.contains('This exact file was already uploaded.\n\nCandidate: Priya Kumar - https://example.my.salesforce.com/' + cand.Id), dupMsg);
        System.assert(!dupMsg.contains('Intake record:'), dupMsg);

        queried.Status__c = 'Rejected';
        queried.Account__c = null;
        queried.Status_Message__c = 'No company name found. Please upload again. Please try again.';
        String rejMsg = WhatsAppWebhook.buildFinalSummary(queried, 'https://example.my.salesforce.com');
        System.assert(!rejMsg.contains('NOT CREATED:'), rejMsg);
        System.assert(rejMsg.startsWith('No company name found. Please send it again. It will be checked by the team.'), rejMsg);
        System.assert(!rejMsg.contains('All set'), rejMsg);
        System.assert(!rejMsg.contains('Intake record:'), rejMsg);

        Opportunity opp = new Opportunity(Id = '006000000000001AAA', Name = 'Apex Developer JD');
        Service__c jdSvc = new Service__c(
            Name = 'apex_jd.pdf',
            Status__c = 'Completed',
            Detected_Type__c = 'Job Description',
            Opportunity__c = opp.Id,
            Opportunity__r = opp
        );
        String jdMsg = WhatsAppWebhook.buildFinalSummary(jdSvc, 'https://example.my.salesforce.com');
        System.assert(jdMsg.contains('\nCreated Job Description: Apex Developer JD - https://example.my.salesforce.com/' + opp.Id), jdMsg);
    }

    @IsTest
    static void test_mediaDownloadQueueable_apiErrorsEmptyBlobAndFinalizer() {
        List<Service__c> svcs = new List<Service__c>{
            new Service__c(Name = 'meta_err.pdf', Source_Channel__c = 'WhatsApp', Status__c = 'New', whatsappfrom__c = AUTH_PHONE),
            new Service__c(Name = 'dl_err.pdf', Source_Channel__c = 'WhatsApp', Status__c = 'New', whatsappfrom__c = AUTH_PHONE),
            new Service__c(Name = 'no_size_empty.pdf', Source_Channel__c = 'WhatsApp', Status__c = 'New', whatsappfrom__c = AUTH_PHONE),
            new Service__c(Name = 'finalizer.pdf', Source_Channel__c = 'WhatsApp', Status__c = 'New', whatsappfrom__c = AUTH_PHONE)
        };
        insert svcs;

        Test.setMock(HttpCalloutMock.class, new WhatsAppErrorMockCallout());
        Test.startTest();
        System.enqueueJob(new WhatsAppMediaDownloadQueueable(svcs[0].Id, 'm1_fail_meta', 'meta_err.pdf'));
        System.enqueueJob(new WhatsAppMediaDownloadQueueable(svcs[1].Id, 'm2_fail_dl', 'dl_err.pdf'));
        System.enqueueJob(new WhatsAppMediaDownloadQueueable(svcs[2].Id, 'm3_empty', 'no_size_empty.pdf'));
        WhatsAppMediaDownloadQueueable.markUnexpectedFailure(svcs[3].Id, new CalloutException('Simulated timeout'));
        Test.stopTest();

        Map<Id, Service__c> byId = new Map<Id, Service__c>([
            SELECT Status__c, Status_Message__c FROM Service__c WHERE Id IN :svcs
        ]);
        System.assertEquals('Failed', byId.get(svcs[0].Id).Status__c);
        System.assertEquals('Failed', byId.get(svcs[1].Id).Status__c);
        System.assertEquals('Rejected', byId.get(svcs[2].Id).Status__c);
        System.assertEquals('Failed', byId.get(svcs[3].Id).Status__c);
    }

    @IsTest
    static void test_userMatching_inactiveBlockedAndPhoneFieldMatches() {
        String inactiveBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.INACT1","from":"' + INACTIVE_USER_PHONE
            + '","type":"document","document":{"id":"docInact","mime_type":"application/pdf","filename":"cv.pdf"}}]}}]}]}';
        String phoneFieldBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.PHN1","from":"' + AUTH_LANDLINE_PHONE
            + '","type":"document","document":{"id":"docPhn","mime_type":"application/pdf","filename":"cv_phone.pdf"}}]}}]}]}';

        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());
        Test.startTest();
        initContext('POST', inactiveBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(inactiveBody) });
        WhatsAppWebhook.doPost();
        initContext('POST', phoneFieldBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(phoneFieldBody) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        User phoneUser = [SELECT Id FROM User WHERE Alias = 'waphn' LIMIT 1];
        List<Service__c> svcs = [SELECT Name, OwnerId, File_Checksum__c FROM Service__c];
        System.assertEquals(1, svcs.size(), 'Inactive user must be blocked while Phone-matched user succeeds');
        System.assertEquals('cv_phone.pdf', svcs[0].Name);
        System.assertEquals(phoneUser.Id, svcs[0].OwnerId);
        System.assertNotEquals(null, svcs[0].File_Checksum__c);
    }

    @IsTest
    static void test_mediaDownload_within10MbAndUnsupportedExtensions() {
        String zipBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.ZIP1","from":"' + AUTH_PHONE
            + '","type":"document","document":{"id":"docZip","mime_type":"application/zip","filename":"archive.zip"}}]}}]}]}';
        Service__c bigValid = new Service__c(
            Name = 'nine_mb.pdf',
            Source_Channel__c = 'WhatsApp',
            Status__c = 'New',
            whatsappfrom__c = AUTH_PHONE
        );
        insert bigValid;

        Long nineMb = 9L * 1024L * 1024L;
        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout(nineMb));
        Test.startTest();
        initContext('POST', zipBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(zipBody) });
        WhatsAppWebhook.doPost();
        System.enqueueJob(new WhatsAppMediaDownloadQueueable(bigValid.Id, 'docNineMb', 'nine_mb.pdf'));
        Test.stopTest();

        Service__c zipSvc = [SELECT Status__c, Detected_Type__c, Acknowledged__c FROM Service__c WHERE Name = 'archive.zip' LIMIT 1];
        System.assertEquals('Rejected', zipSvc.Status__c);
        System.assertEquals('Other', zipSvc.Detected_Type__c);
        System.assertEquals(true, zipSvc.Acknowledged__c);

        Service__c nineMbSvc = [SELECT Status__c, File_Checksum__c FROM Service__c WHERE Id = :bigValid.Id];
        System.assertEquals('New', nineMbSvc.Status__c);
        System.assertNotEquals(null, nineMbSvc.File_Checksum__c);
        System.assertEquals(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :bigValid.Id]);
    }

    @IsTest
    static void test_endToEnd_resumeCreationAndDuplicateChecksum() {
        User authUser = getAuthorizedUser();
        Service__c first = new Service__c(
            Name = 'arjun.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = 'Resume',
            Status__c = 'Queued',
            whatsappfrom__c = AUTH_PHONE
        );
        insert first;
        ContentVersion cv1 = new ContentVersion(
            Title = 'arjun',
            PathOnClient = 'arjun.pdf',
            VersionData = Blob.valueOf('SAME-RESUME-BYTES'),
            FirstPublishLocationId = first.Id
        );
        insert cv1;
        first.File_Checksum__c = [SELECT Checksum FROM ContentVersion WHERE Id = :cv1.Id].Checksum;
        update first;

        Service__c dup = new Service__c(
            Name = 'arjun_copy.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = 'Resume',
            Status__c = 'Queued',
            File_Checksum__c = first.File_Checksum__c,
            whatsappfrom__c = AUTH_PHONE
        );
        insert dup;
        insert new ContentVersion(
            Title = 'arjun_copy',
            PathOnClient = 'arjun_copy.pdf',
            VersionData = Blob.valueOf('SAME-RESUME-BYTES'),
            FirstPublishLocationId = dup.Id
        );

        CandidateCreationPrompt.mockResponse = IntakeTestData.resumeJson('ARJUN KUMAR', 'arjun.wa@example.com', '+91 98765 11111');
        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());

        Test.startTest();
        System.enqueueJob(new IntakeProcessor(first.Id));
        System.enqueueJob(new IntakeProcessor(dup.Id));
        Test.stopTest();

        Service__c firstDone = [SELECT Status__c, Detected_Type__c, Account__c, Acknowledged__c FROM Service__c WHERE Id = :first.Id];
        System.assertEquals('Completed', firstDone.Status__c);
        System.assertEquals('Resume', firstDone.Detected_Type__c);
        System.assertNotEquals(null, firstDone.Account__c);
        System.assertEquals(true, firstDone.Acknowledged__c);

        Service__c dupDone = [SELECT Status__c, Account__c, Acknowledged__c FROM Service__c WHERE Id = :dup.Id];
        System.assertEquals('Duplicate', dupDone.Status__c);
        System.assertEquals(firstDone.Account__c, dupDone.Account__c);
        System.assertEquals(true, dupDone.Acknowledged__c);
        System.assertEquals(1, [SELECT COUNT() FROM Account WHERE Name = 'Arjun Kumar']);
        Account createdAcc = [SELECT OwnerId FROM Account WHERE Id = :firstDone.Account__c];
        System.assertEquals(authUser.Id, createdAcc.OwnerId, 'Candidate Account should be owned by submitting WhatsApp user');
        Contact createdCon = [SELECT OwnerId FROM Contact WHERE AccountId = :firstDone.Account__c AND Candidate_Contact__c = true LIMIT 1];
        System.assertEquals(authUser.Id, createdCon.OwnerId, 'Candidate Contact should be owned by submitting WhatsApp user');
    }

    @IsTest
    static void test_endToEnd_jdCreationAndMissingCompanyRejected() {
        User authUser = getAuthorizedUser();
        Service__c jdSvc = new Service__c(
            Name = 'acme_jd.docx',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = 'Job Description',
            Status__c = 'Queued',
            whatsappfrom__c = AUTH_PHONE
        );
        Service__c noCoSvc = new Service__c(
            Name = 'nocompany_jd.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = 'Job Description',
            Status__c = 'Queued',
            whatsappfrom__c = AUTH_PHONE
        );
        insert new List<Service__c>{ jdSvc, noCoSvc };

        insert new List<ContentVersion>{
            new ContentVersion(Title = 'acme_jd', PathOnClient = 'acme_jd.docx', VersionData = Blob.valueOf('JD-1'), FirstPublishLocationId = jdSvc.Id),
            new ContentVersion(Title = 'nocompany_jd', PathOnClient = 'nocompany_jd.pdf', VersionData = Blob.valueOf('JD-2'), FirstPublishLocationId = noCoSvc.Id)
        };

        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());
        Test.startTest();
        JobDescriptionCreationPrompt.mockResponse = IntakeTestData.jdJson('Acme Corp', 'Salesforce Architect', 'Job Description');
        System.enqueueJob(new IntakeProcessor(jdSvc.Id));
        Test.stopTest();

        Service__c jdDone = [SELECT Status__c, Detected_Type__c, Account__c, Opportunity__c, Job_Description__c, Acknowledged__c FROM Service__c WHERE Id = :jdSvc.Id];
        System.assertEquals('Completed', jdDone.Status__c);
        System.assertEquals('Job Description', jdDone.Detected_Type__c);
        System.assertNotEquals(null, jdDone.Opportunity__c);
        System.assertNotEquals(null, jdDone.Job_Description__c);
        System.assertEquals(true, jdDone.Acknowledged__c);
        Account clientAcc = [SELECT OwnerId FROM Account WHERE Id = :jdDone.Account__c];
        Opportunity createdOpp = [SELECT OwnerId FROM Opportunity WHERE Id = :jdDone.Opportunity__c];
        System.assertEquals(authUser.Id, clientAcc.OwnerId, 'Client Account should be owned by submitting WhatsApp user');
        System.assertEquals(authUser.Id, createdOpp.OwnerId, 'Opportunity should be owned by submitting WhatsApp user');

        // WA-L-001: missing-company JD on WhatsApp asks for client name via NeedsCompanyException
        JobDescriptionCreationPrompt.mockResponse = IntakeTestData.jdJson('Temp Holding Account', 'Developer', 'Job Description');
        try {
            JobDescriptionCreationController.process(JobDescriptionCreationPrompt.mockResponse, noCoSvc.Id, true);
            System.assert(false, 'Expected NeedsCompanyException for missing company name');
        } catch (IntakeProcessor.NeedsCompanyException nc) {
            System.assert(nc.getMessage().contains('Client name needed:'), nc.getMessage());
        }
    }

    @IsTest
    static void test_endToEnd_otherDocAndResumeMissingContactRejected() {
        Service__c ndaSvc = new Service__c(
            Name = 'nda.pdf',
            Source_Channel__c = 'WhatsApp',
            Status__c = 'New',
            whatsappfrom__c = AUTH_PHONE
        );
        Service__c noContactSvc = new Service__c(
            Name = 'nocontact.pdf',
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = 'Resume',
            Status__c = 'Queued',
            whatsappfrom__c = AUTH_PHONE
        );
        insert new List<Service__c>{ ndaSvc, noContactSvc };
        insert new List<ContentVersion>{
            new ContentVersion(Title = 'nda', PathOnClient = 'nda.pdf', VersionData = Blob.valueOf('NDA'), FirstPublishLocationId = ndaSvc.Id),
            new ContentVersion(Title = 'nocontact', PathOnClient = 'nocontact.pdf', VersionData = Blob.valueOf('NO-CONTACT'), FirstPublishLocationId = noContactSvc.Id)
        };

        IntakeRouter.mockResponse = '{"documentType":"Other","confidence":0.95,"reason":"Signed NDA"}';
        String noContactJson = '{"documentType":"Resume","resumes":[{"account":{"name":"No Contact Candidate"}}]}';
        CandidateCreationPrompt.mockResponse = noContactJson;

        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());
        Test.startTest();
        System.enqueueJob(new IntakeRouter(ndaSvc.Id));
        System.enqueueJob(new IntakeProcessor(noContactSvc.Id));
        Test.stopTest();

        Service__c ndaDone = [SELECT Status__c, Detected_Type__c, Acknowledged__c FROM Service__c WHERE Id = :ndaSvc.Id];
        System.assertEquals('Rejected', ndaDone.Status__c);
        System.assertEquals('Other', ndaDone.Detected_Type__c);
        System.assertEquals(true, ndaDone.Acknowledged__c);

        Service__c noContactDone = [SELECT Status__c, Acknowledged__c FROM Service__c WHERE Id = :noContactSvc.Id];
        System.assertEquals(IntakeProcessor.STATUS_NEEDS_REVIEW, noContactDone.Status__c);
        System.assertEquals(false, noContactDone.Acknowledged__c);
        WhatsApp_Chat_Session__c sess = [
            SELECT Pending_Service_Id__c, Pending_Step__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(String.valueOf(noContactSvc.Id), sess.Pending_Service_Id__c);
        System.assertEquals(WhatsAppWebhook.STEP_CONTACT, sess.Pending_Step__c);
    }

    @IsTest
    static void test_conversationalFollowUp_resumeCompanyAndPostCandidate() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        // 1. Resume waiting in Needs Review (no email/phone/LinkedIn) + Job Description missing company
        Service__c noContactSvc = new Service__c(
            Name = 'karthik_cv.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = 'Resume',
            Detected_Type__c = 'Resume',
            Status__c = IntakeProcessor.STATUS_NEEDS_REVIEW,
            whatsappfrom__c = AUTH_PHONE,
            AI_Response__c = '{"documentType":"Resume","resumes":[{"account":{"name":"Karthik Raj"}}]}'
        );
        Service__c noCompanySvc = new Service__c(
            Name = 'cloud_jd.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = 'Job Description',
            Detected_Type__c = 'Job Description',
            Status__c = IntakeProcessor.STATUS_NEEDS_REVIEW,
            whatsappfrom__c = AUTH_LANDLINE_PHONE,
            AI_Response__c = IntakeTestData.jdJson(null, 'Salesforce Architect', 'Job Description')
        );
        insert new List<Service__c>{ noContactSvc, noCompanySvc };
        insert new List<ContentVersion>{
            new ContentVersion(Title = 'karthik_cv', PathOnClient = 'karthik_cv.pdf', VersionData = Blob.valueOf('CV'), FirstPublishLocationId = noContactSvc.Id),
            new ContentVersion(Title = 'cloud_jd', PathOnClient = 'cloud_jd.pdf', VersionData = Blob.valueOf('JD'), FirstPublishLocationId = noCompanySvc.Id)
        };

        insert new List<WhatsApp_Chat_Session__c>{
            new WhatsApp_Chat_Session__c(
                Phone_Digits__c = AiJson.digitsOnly(AUTH_PHONE),
                Pending_Service_Id__c = String.valueOf(noContactSvc.Id),
                Pending_Step__c = WhatsAppWebhook.STEP_CONTACT,
                Expires_At__c = Datetime.now().addHours(1)
            ),
            new WhatsApp_Chat_Session__c(
                Phone_Digits__c = AiJson.digitsOnly(AUTH_LANDLINE_PHONE),
                Pending_Service_Id__c = String.valueOf(noCompanySvc.Id),
                Pending_Step__c = WhatsAppWebhook.STEP_COMPANY,
                Expires_At__c = Datetime.now().addHours(1)
            )
        };

        String followContactBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.FC1","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"karthik.raj@example.com, +91 98765 43210, https://linkedin.com/in/karthikraj99"}}]}}]}]}';
        String freshAfterCompleteBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.FC2","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"bye"}}]}}]}]}';
        String followCompanyBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.FJ1","from":"' + AUTH_LANDLINE_PHONE
            + '","type":"text","text":{"body":"Client: Acme Cloud Corp"}}]}}]}]}';

        Test.startTest();
        initContext('POST', followContactBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(followContactBody) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();

        WhatsApp_Chat_Session__c clearedSess = [
            SELECT Pending_Service_Id__c, Pending_Step__c, Expires_At__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(null, clearedSess.Pending_Service_Id__c, 'Session must clear once candidate completes');
        System.assertEquals(null, clearedSess.Pending_Step__c);

        initContext('POST', freshAfterCompleteBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(freshAfterCompleteBody) });
        WhatsAppWebhook.doPost();

        initContext('POST', followCompanyBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(followCompanyBody) });
        WhatsAppWebhook.doPost();
        Test.stopTest();

        Service__c doneCand = [SELECT Status__c, Account__c, Acknowledged__c FROM Service__c WHERE Id = :noContactSvc.Id];
        System.assertEquals('Completed', doneCand.Status__c);
        System.assertNotEquals(null, doneCand.Account__c);
        System.assertEquals(true, doneCand.Acknowledged__c);

        Account createdAcc = [SELECT Personal_Email__c, Phone, LinkedIn__c FROM Account WHERE Id = :doneCand.Account__c];
        System.assertEquals('karthik.raj@example.com', createdAcc.Personal_Email__c);
        System.assertEquals('https://linkedin.com/in/karthikraj99', createdAcc.LinkedIn__c);

        Service__c doneJd = [SELECT Status__c, Status_Message__c, Client_Name__c, Opportunity__c, Acknowledged__c FROM Service__c WHERE Id = :noCompanySvc.Id];
        System.assertEquals('Completed', doneJd.Status__c, doneJd.Status_Message__c);
        System.assertEquals('Acme Cloud Corp', doneJd.Client_Name__c);
        System.assertNotEquals(null, doneJd.Opportunity__c);

        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assert(!allSent.contains('Reply with an *Email*'), 'Should start fresh instead of asking to add more to completed candidate');
        System.assert(!allSent.contains('Please do not reply'), allSent);
        System.assert(allSent.contains('I\'ve got those details'), allSent);
        System.assert(allSent.contains('Creating the Job Description for *Acme Cloud Corp* now'), allSent);
        System.assert(allSent.contains(WhatsAppWebhook.DEFAULT_FINAL_FOOTER), allSent);
    }

    @IsTest
    static void test_resumeDocxWithTextCopyFollowUpLinksOriginalFile() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        Service__c svc = new Service__c(
            Name = 'vikram_singh_resume.docx',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = 'Resume',
            Detected_Type__c = 'Resume',
            Status__c = IntakeProcessor.STATUS_NEEDS_REVIEW,
            whatsappfrom__c = AUTH_PHONE,
            AI_Response__c = '{"documentType":"Resume","resumes":[{"account":{"name":"VIKRAM SINGH","designation":"Frontend Developer","experience":"2 years"},"skills":[{"name":"React.js","proficiency":"Intermediate","Category":"Technical"}]}]}'
        );
        insert svc;

        ContentVersion origCv = new ContentVersion(
            Title = 'vikram_singh_resume',
            PathOnClient = 'vikram_singh_resume.docx',
            VersionData = Blob.valueOf('DOCX'),
            FirstPublishLocationId = svc.Id
        );
        insert origCv;
        ContentVersion textCopyCv = new ContentVersion(
            Title = 'vikram_singh_resume' + IntakeProcessor.TEXT_COPY_SUFFIX,
            PathOnClient = 'vikram_singh_resume (text copy).pdf',
            VersionData = Blob.valueOf('PDF text copy'),
            FirstPublishLocationId = svc.Id
        );
        insert textCopyCv;

        insert new WhatsApp_Chat_Session__c(
            Phone_Digits__c = AiJson.digitsOnly(AUTH_PHONE),
            Pending_Service_Id__c = String.valueOf(svc.Id),
            Pending_Step__c = WhatsAppWebhook.STEP_CONTACT,
            Expires_At__c = Datetime.now().addHours(2)
        );

        String replyBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.VIK1","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"vikram.singh@example.com, 91 9000525786"}}]}}]}]}';

        Test.startTest();
        initContext('POST', replyBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(replyBody) });
        WhatsAppWebhook.doPost();
        Test.stopTest();

        Service__c done = [SELECT Status__c, Account__c, Acknowledged__c FROM Service__c WHERE Id = :svc.Id];
        System.assertEquals('Completed', done.Status__c);
        System.assertNotEquals(null, done.Account__c);
        System.assertEquals(true, done.Acknowledged__c);

        Account cand = [SELECT Name, Personal_Email__c, Phone, FileName__c FROM Account WHERE Id = :done.Account__c];
        System.assertEquals('Vikram Singh', cand.Name);
        System.assertEquals('vikram.singh@example.com', cand.Personal_Email__c);
        System.assertEquals('91 9000525786', cand.Phone);
        System.assertEquals('vikram_singh_resume.docx', cand.FileName__c, 'Should link original DOCX, not the (text copy)');

        List<ContentDocumentLink> accLinks = [
            SELECT ContentDocument.Title FROM ContentDocumentLink WHERE LinkedEntityId = :cand.Id
        ];
        System.assertEquals(1, accLinks.size());
        System.assertEquals('vikram_singh_resume', accLinks[0].ContentDocument.Title);
    }

    @IsTest
    static void test_enabledFalseAndRetrySuppression() {
        IntakeRouter.cachedSettings = null;
        IntakeRouter.Settings cfg = IntakeRouter.getSettings();
        cfg.enabled = false;
        cfg.retryChannels = new Set<String>{ 'Email', 'WhatsApp' };
        cfg.maxRetries = 2;

        String body = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.PAUSED1","from":"' + AUTH_PHONE
            + '","type":"document","document":{"id":"docPaused","mime_type":"application/pdf","filename":"paused.pdf"}}]}}]}]}';
        initContext('POST', body, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(body) });
        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());

        Test.startTest();
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        Service__c pausedSvc = [SELECT Status__c, Acknowledged__c FROM Service__c WHERE Name = 'paused.pdf' LIMIT 1];
        System.assertEquals('New', pausedSvc.Status__c, 'Paused pipeline must not process New records');
        System.assertEquals(0, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :pausedSvc.Id]);

        // Retry 0 Failed should NOT notify yet; Retry 2 Failed SHOULD notify
        pausedSvc.Status__c = 'Failed';
        pausedSvc.Retry_Count__c = 0;
        update pausedSvc;
        System.assertEquals(false, [SELECT Acknowledged__c FROM Service__c WHERE Id = :pausedSvc.Id].Acknowledged__c);

        pausedSvc.Status__c = 'New';
        update pausedSvc;
        pausedSvc.Status__c = 'Failed';
        pausedSvc.Retry_Count__c = 2;
        update pausedSvc;
        System.assertEquals(true, [SELECT Acknowledged__c FROM Service__c WHERE Id = :pausedSvc.Id].Acknowledged__c);
    }

    @IsTest
    static void test_settingsIncludeMaxMbAndRestriction() {
        IntakeRouter.cachedSettings = null;
        IntakeRouter.Settings cfg = IntakeRouter.getSettings();
        System.assert(cfg.retryChannels.contains('Email'));
        System.assertEquals(true, cfg.restrictWhatsAppToInternal);
        System.assertEquals(10, cfg.maxUploadFileMb);
    }

    @IsTest
    static void test_candidateOwnerResolution_prefersServiceSender() {
        User phoneUser = [SELECT Id, Email FROM User WHERE Alias = 'waphn' LIMIT 1];
        User authUser = getAuthorizedUser();

        // Case 1: Service owned by running user (like Email/Platform Event context), EmailFrom__c identifies sender
        Service__c emailSvc = new Service__c(
            Name = 'email_cand.pdf',
            Source_Channel__c = 'Email',
            emailfrom__c = phoneUser.Email,
            Status__c = 'Queued'
        );
        // Case 2: Service explicitly owned by authUser without EmailFrom__c / WhatsappFrom__c
        Service__c ownerSvc = new Service__c(
            Name = 'owner_cand.pdf',
            OwnerId = authUser.Id,
            Status__c = 'Queued'
        );
        insert new List<Service__c>{ emailSvc, ownerSvc };

        String json1 = IntakeTestData.resumeJson('Meera Nair', 'meera.owner@example.com', '+91 98111 22233');
        String json2 = IntakeTestData.resumeJson('Vikram Rao', 'vikram.owner@example.com', '+91 98111 22244');

        Test.startTest();
        CandidateCreationController.Result r1 = CandidateCreationController.process(json1, null, emailSvc.Id, true);
        CandidateCreationController.Result r2 = CandidateCreationController.process(json2, null, ownerSvc.Id, true);
        Id nullSvcOwner = JobDescriptionCreationController.resolveOwner((Id) null);
        Test.stopTest();

        Account acc1 = [SELECT OwnerId FROM Account WHERE Id = :r1.primaryAccountId];
        Contact con1 = [SELECT OwnerId FROM Contact WHERE AccountId = :r1.primaryAccountId AND Candidate_Contact__c = true LIMIT 1];
        System.assertEquals(phoneUser.Id, acc1.OwnerId, 'Account owner should match active EmailFrom__c user');
        System.assertEquals(phoneUser.Id, con1.OwnerId, 'Contact owner should match active EmailFrom__c user');

        Account acc2 = [SELECT OwnerId FROM Account WHERE Id = :r2.primaryAccountId];
        System.assertEquals(authUser.Id, acc2.OwnerId, 'Account owner should match active standard Service__c OwnerId');
        System.assertEquals(UserInfo.getUserId(), nullSvcOwner);
    }

    @IsTest
    static void test_whatsappDocxUnreadableGetsTextCopyAndRoutes() {
        User authUser = getAuthorizedUser();
        Service__c waDocx = new Service__c(
            Name = 'Riya_Resume.docx',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Status__c = 'New',
            emailfrom__c = authUser.Email,
            whatsappfrom__c = AUTH_PHONE
        );
        insert waDocx;

        Compression.ZipWriter w = new Compression.ZipWriter();
        w.addEntry('word/document.xml', Blob.valueOf(
            '<?xml version="1.0"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>'
            + '<w:p><w:r><w:t>Riya Menon Business Analyst Chennai riya.menon@example.com +91 98765 44321 5 years experience</w:t></w:r></w:p>'
            + '</w:body></w:document>'
        ));
        insert new ContentVersion(
            Title = 'Riya_Resume',
            PathOnClient = 'Riya_Resume.docx',
            VersionData = w.getArchive(),
            FirstPublishLocationId = waDocx.Id
        );

        IntakeRouter.mockResponse = '{"documentType":"Other","confidence":0.1,"reason":"File content is not readable or empty."}';
        Test.startTest();
        System.enqueueJob(new IntakeRouter(waDocx.Id));
        Test.stopTest();

        System.assertEquals(waDocx.Id, IntakeRouter.lastTextCopyFor, 'WhatsApp DOCX should generate PDF text copy');
        Service__c mid = [SELECT Status__c, Status_Message__c, Acknowledged__c FROM Service__c WHERE Id = :waDocx.Id];
        System.assertEquals('New', mid.Status__c, 'Should remain New while text copy is queued');
        System.assertEquals(false, mid.Acknowledged__c, 'Should not send premature rejection reply');
        System.assertEquals(1, [
            SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :waDocx.Id AND ContentDocument.Title LIKE '%(text copy)'
        ]);
    }

    @IsTest
    static void test_whatsappDocxWithTextCopyRoutesToResume() {
        User authUser = getAuthorizedUser();
        Service__c waDocx = new Service__c(
            Name = 'Riya_Resume2.docx',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Status__c = 'New',
            emailfrom__c = authUser.Email,
            whatsappfrom__c = AUTH_PHONE
        );
        insert waDocx;
        insert new ContentVersion(
            Title = 'Riya_Resume2' + IntakeProcessor.TEXT_COPY_SUFFIX,
            PathOnClient = 'Riya_Resume2 (text copy).pdf',
            VersionData = Blob.valueOf('Riya Menon Business Analyst Chennai'),
            FirstPublishLocationId = waDocx.Id
        );

        IntakeRouter.mockResponse = '{"documentType":"Resume","confidence":0.95,"reason":"Candidate CV"}';
        Test.startTest();
        System.enqueueJob(new IntakeRouter(waDocx.Id));
        Test.stopTest();

        Service__c routed = [SELECT Status__c, Detected_Type__c, Requested_Type__c FROM Service__c WHERE Id = :waDocx.Id];
        System.assertEquals('Queued', routed.Status__c);
        System.assertEquals('Resume', routed.Detected_Type__c);
    }

    @IsTest
    static void test_passwordProtectedPdfRejectedAcrossAllChannels() {
        Blob lockedPdf = Blob.valueOf('%PDF-1.4\n1 0 obj<< /Filter /Standard /V 2 /R 3 /O <abc> /U <def> >>endobj\ntrailer<< /Encrypt 1 0 R >>\n%%EOF');
        Blob normalPdf = Blob.valueOf('%PDF-1.4\n1 0 obj<<>>endobj\n(Candidate with encryption experience)\ntrailer<<>>\n%%EOF');

        System.assertEquals(true, IntakeRouter.isPasswordProtectedPdf(lockedPdf));
        System.assertEquals(false, IntakeRouter.isPasswordProtectedPdf(normalPdf));

        User authUser = getAuthorizedUser();

        // 1. WhatsApp media download path rejects locked PDF immediately with clear reply wording
        Service__c waLocked = new Service__c(
            Name = 'Resume_Locked.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Status__c = 'New',
            emailfrom__c = authUser.Email,
            whatsappfrom__c = AUTH_PHONE
        );
        // 2. IntakeRouter (Email / WhatsApp) rejects locked PDF before AI call
        Service__c routerLocked = new Service__c(
            Name = 'JD_Locked.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'Email',
            Status__c = 'New',
            emailfrom__c = authUser.Email
        );
        // 3. IntakeProcessor (UI Upload) rejects locked PDF before AI call
        Service__c procLocked = new Service__c(
            Name = 'UI_Locked.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'UI Upload',
            Requested_Type__c = 'Resume',
            Status__c = 'Queued',
            emailfrom__c = authUser.Email
        );
        insert new List<Service__c>{ waLocked, routerLocked, procLocked };

        insert new List<ContentVersion>{
            new ContentVersion(Title = 'JD_Locked', PathOnClient = 'JD_Locked.pdf', VersionData = lockedPdf, FirstPublishLocationId = routerLocked.Id),
            new ContentVersion(Title = 'UI_Locked', PathOnClient = 'UI_Locked.pdf', VersionData = lockedPdf, FirstPublishLocationId = procLocked.Id)
        };

        Test.setMock(HttpCalloutMock.class, new LockedPdfMediaMock(lockedPdf));
        Test.startTest();
        System.enqueueJob(new WhatsAppMediaDownloadQueueable(waLocked.Id, 'm_locked', 'Resume_Locked.pdf'));
        System.enqueueJob(new IntakeRouter(routerLocked.Id));
        System.enqueueJob(new IntakeProcessor(procLocked.Id));
        Test.stopTest();

        for (Service__c res : [
            SELECT Name, Status__c, Detected_Type__c, Status_Message__c
            FROM Service__c WHERE Id IN :new List<Id>{ waLocked.Id, routerLocked.Id, procLocked.Id }
        ]) {
            System.assertEquals('Rejected', res.Status__c, res.Name + ' should be Rejected');
            System.assertEquals('Other', res.Detected_Type__c);
            System.assertEquals(IntakeRouter.PASSWORD_PDF_MESSAGE, res.Status_Message__c);
        }

        String summary = WhatsAppWebhook.buildFinalSummary(
            [SELECT Id, Name, Status__c, Status_Message__c, Detected_Type__c, Account__c, Opportunity__c FROM Service__c WHERE Id = :waLocked.Id],
            'https://example.com'
        );
        System.assert(!summary.contains('NOT CREATED:'), summary);
        System.assert(summary.contains('password-protected'), summary);
    }

    private class LockedPdfMediaMock implements HttpCalloutMock {
        private Blob body;
        LockedPdfMediaMock(Blob body) { this.body = body; }
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            String url = req.getEndpoint();
            if (url.contains('lookaside.fbsbx.com') || url.contains('Meta_WhatsApp_Media')) {
                res.setStatusCode(200);
                res.setBodyAsBlob(body);
            } else if (url.contains('m_locked')) {
                res.setStatusCode(200);
                res.setBody('{"url":"https://lookaside.fbsbx.com/locked","file_size":' + body.size() + '}');
            } else {
                res.setStatusCode(200);
                res.setBody('{"messages":[{"id":"mock"}]}');
            }
            return res;
        }
    }

    private class WhatsAppErrorMockCallout implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            String url = req.getEndpoint();
            if (url.contains('lookaside.fbsbx.com/fail') || url.contains('Meta_WhatsApp_Media/fail')) {
                res.setStatusCode(500);
                res.setBody('Download error');
            } else if (url.contains('lookaside.fbsbx.com/empty') || url.contains('Meta_WhatsApp_Media/empty')) {
                res.setStatusCode(200);
                res.setBodyAsBlob(Blob.valueOf(''));
            } else if (url.contains('m1_fail_meta')) {
                res.setStatusCode(500);
                res.setBody('Metadata error');
            } else if (url.contains('m2_fail_dl')) {
                res.setStatusCode(200);
                res.setBody('{"url": "https://lookaside.fbsbx.com/fail"}');
            } else if (url.contains('m3_empty')) {
                res.setStatusCode(200);
                res.setBody('{"url": "https://lookaside.fbsbx.com/empty"}');
            } else {
                res.setStatusCode(200);
                res.setBody('{"messages": [{"id": "mock"}]}');
            }
            return res;
        }
    }

    private class WhatsAppMockCallout implements HttpCalloutMock {
        private Long mockFileSize;
        public List<String> capturedPostBodies = new List<String>();
        WhatsAppMockCallout() { this.mockFileSize = 1024L; }
        WhatsAppMockCallout(Long mockFileSize) { this.mockFileSize = mockFileSize; }

        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            if (req.getMethod() == 'GET' && (req.getEndpoint().contains('lookaside.fbsbx.com') || req.getEndpoint().contains('Meta_WhatsApp_Media'))) {
                res.setBodyAsBlob(Blob.valueOf('Mock content'));
            } else if (req.getMethod() == 'GET') {
                res.setBody('{"url": "https://lookaside.fbsbx.com/mock", "file_size": ' + mockFileSize + ', "mime_type": "application/pdf"}');
            } else {
                capturedPostBodies.add(req.getBody());
                res.setBody('{"messages": [{"id": "mock"}]}');
            }
            return res;
        }
    }

    @IsTest
    static void test_welcomeMenuAndInteractiveSelectionFlow() {
        WhatsAppUtils.cachedSiteBaseUrl = 'https://example.my.site.com/Whatsapp';
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
            WhatsApp_Enabled__c = true,
            Send_Welcome_Menu__c = true,
            Send_Welcome_Image__c = true,
            Send_Receipt_Reply__c = true,
            Send_Final_Reply__c = true
        );
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        // 1. Greeting sends greeting image + Quadrobay Welcome card without creating a Service__c row
        String helloBody = JSON.serialize(new Map<String, Object>{
            'entry' => new List<Object>{
                new Map<String, Object>{
                    'changes' => new List<Object>{
                        new Map<String, Object>{
                            'value' => new Map<String, Object>{
                                'messages' => new List<Object>{
                                    new Map<String, Object>{
                                        'id' => 'wamid.HELLO1',
                                        'from' => AUTH_PHONE,
                                        'type' => 'text',
                                        'text' => new Map<String, Object>{ 'body' => 'Hi' }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        });

        Test.startTest();
        initContext('POST', helloBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(helloBody) });
        WhatsAppWebhook.doPost();

        // 2. Tap Resume -> stores session selection and replies with Resume instructions
        String btnResumeBody = JSON.serialize(new Map<String, Object>{
            'entry' => new List<Object>{
                new Map<String, Object>{
                    'changes' => new List<Object>{
                        new Map<String, Object>{
                            'value' => new Map<String, Object>{
                                'messages' => new List<Object>{
                                    new Map<String, Object>{
                                        'id' => 'wamid.BTN1',
                                        'from' => AUTH_PHONE,
                                        'type' => 'interactive',
                                        'interactive' => new Map<String, Object>{
                                            'type' => 'button_reply',
                                            'button_reply' => new Map<String, Object>{ 'id' => WhatsAppWebhook.BTN_RESUME, 'title' => 'Resume' }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        });
        initContext('POST', btnResumeBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(btnResumeBody) });
        WhatsAppWebhook.doPost();

        // 2b. Tapping Job Description or Content Text directly while Resume is active is blocked (must tap Change Option)
        String blockedJdTap = btnResumeBody
            .replace('wamid.BTN1', 'wamid.BTN_BLOCK_JD')
            .replace(WhatsAppWebhook.BTN_RESUME, WhatsAppWebhook.BTN_JD)
            .replace('"Resume"', '"Job Description"');
        initContext('POST', blockedJdTap, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(blockedJdTap) });
        WhatsAppWebhook.doPost();

        String blockedTextTap = btnResumeBody
            .replace('wamid.BTN1', 'wamid.BTN_BLOCK_TXT')
            .replace(WhatsAppWebhook.BTN_RESUME, WhatsAppWebhook.BTN_TEXT)
            .replace('"Resume"', '"Content Text"');
        initContext('POST', blockedTextTap, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(blockedTextTap) });
        WhatsAppWebhook.doPost();

        System.assertEquals(
            IntakeController.TYPE_RESUME,
            [SELECT Selected_Type__c FROM WhatsApp_Chat_Session__c WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE) LIMIT 1].Selected_Type__c,
            'Direct taps on JD/Content Text while Resume is active must not overwrite Selected_Type__c'
        );

        // 3. Sending PDF uses Requested_Type__c = 'Resume' and clears session selection
        String pdfBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.RESPDF1","from":"' + AUTH_PHONE
            + '","type":"document","document":{"id":"docRes1","mime_type":"application/pdf","filename":"Priya_CV.pdf"}}]}}]}]}';
        initContext('POST', pdfBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(pdfBody) });
        WhatsAppWebhook.doPost();

        // 4. Tap Job Description -> send PDF -> sets Requested_Type__c = 'Job Description'
        String btnJdBody = JSON.serialize(new Map<String, Object>{
            'entry' => new List<Object>{
                new Map<String, Object>{
                    'changes' => new List<Object>{
                        new Map<String, Object>{
                            'value' => new Map<String, Object>{
                                'messages' => new List<Object>{
                                    new Map<String, Object>{
                                        'id' => 'wamid.BTN2',
                                        'from' => AUTH_PHONE,
                                        'type' => 'interactive',
                                        'interactive' => new Map<String, Object>{
                                            'type' => 'button_reply',
                                            'button_reply' => new Map<String, Object>{ 'id' => WhatsAppWebhook.BTN_JD, 'title' => 'Job Description' }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        });
        initContext('POST', btnJdBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(btnJdBody) });
        WhatsAppWebhook.doPost();

        String jdPdfBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.JDPDF1","from":"' + AUTH_PHONE
            + '","type":"document","document":{"id":"docJd1","mime_type":"application/pdf","filename":"Apex_JD.pdf"}}]}}]}]}';
        initContext('POST', jdPdfBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(jdPdfBody) });
        WhatsAppWebhook.doPost();

        // 5. Tap Content Text -> Tap Change Option (Menu) -> check session clears
        String btnTextBody = JSON.serialize(new Map<String, Object>{
            'entry' => new List<Object>{
                new Map<String, Object>{
                    'changes' => new List<Object>{
                        new Map<String, Object>{
                            'value' => new Map<String, Object>{
                                'messages' => new List<Object>{
                                    new Map<String, Object>{
                                        'id' => 'wamid.BTN3',
                                        'from' => AUTH_PHONE,
                                        'type' => 'interactive',
                                        'interactive' => new Map<String, Object>{
                                            'type' => 'button_reply',
                                            'button_reply' => new Map<String, Object>{ 'id' => WhatsAppWebhook.BTN_TEXT, 'title' => 'Content Text' }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        });
        initContext('POST', btnTextBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(btnTextBody) });
        WhatsAppWebhook.doPost();

        String btnMenuBody = JSON.serialize(new Map<String, Object>{
            'entry' => new List<Object>{
                new Map<String, Object>{
                    'changes' => new List<Object>{
                        new Map<String, Object>{
                            'value' => new Map<String, Object>{
                                'messages' => new List<Object>{
                                    new Map<String, Object>{
                                        'id' => 'wamid.BTN4',
                                        'from' => AUTH_PHONE,
                                        'type' => 'interactive',
                                        'interactive' => new Map<String, Object>{
                                            'type' => 'button_reply',
                                            'button_reply' => new Map<String, Object>{ 'id' => WhatsAppWebhook.BTN_MENU, 'title' => 'Change Option' }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        });
        initContext('POST', btnMenuBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(btnMenuBody) });
        WhatsAppWebhook.doPost();

        // 6. Typing "hello" again still sends mascot sticker (no cooldown), while Change Option did not repeat it
        String helloBody2 = helloBody.replace('wamid.HELLO1', 'wamid.HELLO2').replace('"Hi"', '"hello"');
        initContext('POST', helloBody2, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(helloBody2) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        List<Service__c> svcs = [SELECT Name, Requested_Type__c FROM Service__c ORDER BY CreatedDate ASC, Name ASC];
        System.assertEquals(2, svcs.size(), 'Only actual Resume/JD submissions should create Service__c records');
        Map<String, String> typeByName = new Map<String, String>();
        for (Service__c s : svcs) typeByName.put(s.Name, s.Requested_Type__c);
        System.assertEquals(IntakeController.TYPE_RESUME, typeByName.get('Priya_CV.pdf'));
        System.assertEquals(IntakeController.TYPE_JD, typeByName.get('Apex_JD.pdf'));

        WhatsApp_Chat_Session__c sess = [
            SELECT Selected_Type__c, Last_Welcomed_At__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(null, sess.Selected_Type__c);
        System.assertNotEquals(null, sess.Last_Welcomed_At__c);

        Integer stickerCount = 0;
        for (String payload : mock.capturedPostBodies) {
            if (payload.contains('"type":"sticker"')) stickerCount++;
        }
        System.assertEquals(2, stickerCount, 'Sticker should send on both typed greetings but skip Change Option button');
        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assert(allSent.contains('QuadrobayWelcomeSticker'), allSent);
        System.assert(allSent.contains('"type":"sticker"'), allSent);
        System.assert(allSent.contains('QBFullLogo'), allSent);
        System.assert(allSent.contains(WhatsAppWebhook.DEFAULT_WELCOME_TITLE), allSent);
        System.assert(!allSent.contains('PDF, DOCX & Text'), allSent);
        System.assert(allSent.contains(WhatsAppWebhook.BTN_RESUME), allSent);
        System.assert(allSent.contains(WhatsAppWebhook.BTN_JD), allSent);
        System.assert(allSent.contains(WhatsAppWebhook.BTN_TEXT), allSent);
        System.assert(allSent.contains('already have *Resume* selected'), allSent);

        Map<String, String> prev = WhatsAppWebhook.previewReplies();
        System.assertEquals(WhatsAppWebhook.DEFAULT_WELCOME_TITLE, prev.get('welcomeTitle'));
        System.assert(prev.get('welcomeLogoUrl').contains('QBFullLogo'));
    }

    @IsTest
    static void test_humanoidMissingDetails_promptsAndUpdatesMissingLinkedIn() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        Service__c svc = new Service__c(
            Name = 'divya_nair_resume.docx',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = 'Resume',
            Detected_Type__c = 'Resume',
            Status__c = IntakeProcessor.STATUS_NEEDS_REVIEW,
            whatsappfrom__c = AUTH_PHONE,
            AI_Response__c = '{"documentType":"Resume","resumes":[{"account":{"name":"DIVYA NAIR"}}]}'
        );
        insert svc;
        insert new ContentVersion(
            Title = 'divya_nair_resume',
            PathOnClient = 'divya_nair_resume.docx',
            VersionData = Blob.valueOf('Divya Resume'),
            FirstPublishLocationId = svc.Id
        );
        insert new WhatsApp_Chat_Session__c(
            Phone_Digits__c = AiJson.digitsOnly(AUTH_PHONE),
            Pending_Service_Id__c = String.valueOf(svc.Id),
            Pending_Step__c = WhatsAppWebhook.STEP_CONTACT,
            Expires_At__c = Datetime.now().addHours(1)
        );

        String emailPhoneBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DN1","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"divyanair@gmail.com, 916788876907"}}]}}]}]}';
        String linkedInBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DN2","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"linkedin.com/in/divya-nair"}}]}}]}]}';

        Test.startTest();
        initContext('POST', emailPhoneBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(emailPhoneBody) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();

        WhatsApp_Chat_Session__c midSess = [
            SELECT Pending_Service_Id__c, Pending_Step__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(String.valueOf(svc.Id), midSess.Pending_Service_Id__c);
        System.assertEquals(WhatsAppWebhook.STEP_MISSING_DETAILS, midSess.Pending_Step__c);

        initContext('POST', linkedInBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(linkedInBody) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        Service__c doneSvc = [SELECT Status__c, Account__c, Acknowledged__c FROM Service__c WHERE Id = :svc.Id];
        System.assertEquals('Completed', doneSvc.Status__c);
        System.assertEquals(true, doneSvc.Acknowledged__c);

        Account candAcc = [SELECT Personal_Email__c, Phone, LinkedIn__c FROM Account WHERE Id = :doneSvc.Account__c];
        System.assertEquals('divyanair@gmail.com', candAcc.Personal_Email__c);
        System.assertEquals('https://linkedin.com/in/divya-nair', candAcc.LinkedIn__c);

        Contact candCt = [SELECT LinkedIn__c FROM Contact WHERE AccountId = :candAcc.Id AND Candidate_Contact__c = true LIMIT 1];
        System.assertEquals('https://linkedin.com/in/divya-nair', candCt.LinkedIn__c);

        WhatsApp_Chat_Session__c endSess = [
            SELECT Pending_Service_Id__c, Pending_Step__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(null, endSess.Pending_Service_Id__c);
        System.assertEquals(null, endSess.Pending_Step__c);

        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assert(allSent.contains('LinkedIn URL'), allSent);
        System.assert(allSent.contains(WhatsAppWebhook.BTN_DONE), allSent);
        System.assert(allSent.contains('Added') || allSent.contains('added *LinkedIn URL*'), allSent);
    }

    @IsTest
    static void test_humanoidMissingDetails_doneButtonAndClosingWordsClearSession() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Account acc = new Account(
            Name = 'Meera Krishnan',
            RecordTypeId = candRt,
            Personal_Email__c = 'meera.k@example.com',
            Phone = '+91 9811122233'
        );
        insert acc;

        Service__c svc = new Service__c(
            Name = 'meera.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Detected_Type__c = 'Resume',
            Status__c = 'Queued',
            whatsappfrom__c = AUTH_PHONE
        );
        insert svc;

        Test.startTest();
        svc.Status__c = 'Completed';
        svc.Account__c = acc.Id;
        update svc;

        WhatsApp_Chat_Session__c sess1 = [
            SELECT Pending_Service_Id__c, Pending_Step__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(WhatsAppWebhook.STEP_MISSING_DETAILS, sess1.Pending_Step__c);

        String randomText = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.MK1","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"wait checking"}}]}}]}]}';
        initContext('POST', randomText, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(randomText) });
        WhatsAppWebhook.doPost();

        WhatsApp_Chat_Session__c stillWaiting = [
            SELECT Pending_Step__c FROM WhatsApp_Chat_Session__c WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(WhatsAppWebhook.STEP_MISSING_DETAILS, stillWaiting.Pending_Step__c);

        String byeText = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.MK2","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"bye"}}]}}]}]}';
        initContext('POST', byeText, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(byeText) });
        WhatsAppWebhook.doPost();

        WhatsApp_Chat_Session__c clearedByBye = [
            SELECT Pending_Service_Id__c, Pending_Step__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(null, clearedByBye.Pending_Service_Id__c);
        System.assertEquals(null, clearedByBye.Pending_Step__c);

        // Also verify tapping Done button directly clears an active STEP_MISSING_DETAILS session
        upsert new WhatsApp_Chat_Session__c(
            Phone_Digits__c = AiJson.digitsOnly(AUTH_PHONE),
            Pending_Service_Id__c = String.valueOf(svc.Id),
            Pending_Step__c = WhatsAppWebhook.STEP_MISSING_DETAILS,
            Expires_At__c = Datetime.now().addMinutes(15)
        ) WhatsApp_Chat_Session__c.Fields.Phone_Digits__c;

        String doneBtn = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.MK3","from":"' + AUTH_PHONE
            + '","type":"interactive","interactive":{"type":"button_reply","button_reply":{"id":"'
            + WhatsAppWebhook.BTN_DONE + '","title":"Done"}}}]}}]}]}';
        initContext('POST', doneBtn, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(doneBtn) });
        WhatsAppWebhook.doPost();
        Test.stopTest();

        WhatsApp_Chat_Session__c clearedByBtn = [
            SELECT Pending_Service_Id__c, Pending_Step__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(null, clearedByBtn.Pending_Service_Id__c);
        System.assertEquals(null, clearedByBtn.Pending_Step__c);

        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assert(allSent.contains('didn\'t catch their *LinkedIn URL*'), allSent);
        System.assert(allSent.contains('No problem at all'), allSent);
    }

    @IsTest
    static void test_humanoidContactCorrection_updatesAccountAndContactBeforeAndAfterCompletion() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Account acc = new Account(
            Name = 'Divya Nair',
            RecordTypeId = candRt,
            Personal_Email__c = 'wrong.divya@gmail.com',
            Phone = '910000000000',
            Phone_Normalized__c = '910000000000'
        );
        insert acc;
        Contact ct = new Contact(
            AccountId = acc.Id,
            FirstName = 'Divya',
            LastName = 'Nair',
            Email = 'wrong.divya@gmail.com',
            Personal_Email__c = 'wrong.divya@gmail.com',
            Phone = '910000000000',
            Candidate_Contact__c = true,
            Contact_Type__c = 'Candidates'
        );
        insert ct;

        Service__c svc = new Service__c(
            Name = 'divya_typo.docx',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Detected_Type__c = 'Resume',
            Status__c = 'Completed',
            Acknowledged__c = true,
            Account__c = acc.Id,
            whatsappfrom__c = AUTH_PHONE
        );
        insert svc;

        // 1. Active STEP_MISSING_DETAILS session: user corrects wrong email & phone while LinkedIn is still missing
        insert new WhatsApp_Chat_Session__c(
            Phone_Digits__c = AiJson.digitsOnly(AUTH_PHONE),
            Pending_Service_Id__c = String.valueOf(svc.Id),
            Pending_Step__c = WhatsAppWebhook.STEP_MISSING_DETAILS,
            Expires_At__c = Datetime.now().addMinutes(15)
        );

        String fixInStepBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.FIX1","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"sorry wrong email & number: divya.corrected@gmail.com, +91 98765 43210"}}]}}]}]}';
        // 2. After session cleared: user sends another phone/email correction + LinkedIn
        String fixPostCompleteBody = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.FIX2","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"actually use +91 99887 76655, final.divya@gmail.com, linkedin.com/in/divya-final"}}]}}]}]}';

        Test.startTest();
        initContext('POST', fixInStepBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(fixInStepBody) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();

        Account afterStep1 = [SELECT Personal_Email__c, Phone, Phone_Normalized__c, LinkedIn__c FROM Account WHERE Id = :acc.Id];
        System.assertEquals('divya.corrected@gmail.com', afterStep1.Personal_Email__c);
        System.assertEquals('+91 98765 43210', afterStep1.Phone);
        System.assertEquals('9876543210', afterStep1.Phone_Normalized__c);
        System.assertEquals(null, afterStep1.LinkedIn__c);

        initContext('POST', fixPostCompleteBody, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(fixPostCompleteBody) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        Account afterStep2 = [SELECT Personal_Email__c, Phone, Phone_Normalized__c, LinkedIn__c FROM Account WHERE Id = :acc.Id];
        System.assertEquals('final.divya@gmail.com', afterStep2.Personal_Email__c);
        System.assertEquals('+91 99887 76655', afterStep2.Phone);
        System.assertEquals('9988776655', afterStep2.Phone_Normalized__c);
        System.assertEquals('https://linkedin.com/in/divya-final', afterStep2.LinkedIn__c);

        Contact ctAfter = [SELECT Email, Personal_Email__c, Phone, LinkedIn__c FROM Contact WHERE Id = :ct.Id];
        System.assertEquals('final.divya@gmail.com', ctAfter.Email);
        System.assertEquals('final.divya@gmail.com', ctAfter.Personal_Email__c);
        System.assertEquals('+91 99887 76655', ctAfter.Phone);
        System.assertEquals('https://linkedin.com/in/divya-final', ctAfter.LinkedIn__c);

        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assertEquals(2, mock.capturedPostBodies.size(), 'Each contact update should send only one confirmed message: ' + allSent);
        System.assert(!allSent.contains('Adding those details'), allSent);
        System.assert(!allSent.contains('contact details in Salesforce now'), allSent);
        System.assert(allSent.contains('updated *Email and Phone number*'), allSent);
        System.assert(allSent.contains('Everything is complete now'), allSent);
    }

    @IsTest
    static void test_dynamicReplyTemplateOverridesPromptsAndButtons() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        insert new List<WhatsApp_Reply_Template__c>{
            new WhatsApp_Reply_Template__c(
                Name = 'Custom Missing Fields',
                Event_Key__c = WhatsAppWebhook.TPL_MISSING_FIELDS,
                Body_Text__c = 'Saved {candidateName} at {link}! Still need {missingFields}.',
                Buttons_JSON__c = JSON.serialize(new List<Map<String, String>>{
                    new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_DONE, 'title' => 'All Good' }
                }),
                Is_Active__c = true
            ),
            new WhatsApp_Reply_Template__c(
                Name = 'Custom Updated Confirmation',
                Event_Key__c = WhatsAppWebhook.TPL_CANDIDATE_UPDATED,
                Body_Text__c = 'Sweet! {candidateName} now has {updatedFields} ({link}).',
                Is_Active__c = true
            )
        };
        WhatsAppWebhook.clearTemplateCache();

        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Account acc = new Account(
            Name = 'Aarav Mehta',
            RecordTypeId = candRt,
            Personal_Email__c = 'aarav@example.com',
            Phone = '+91 9822233344'
        );
        insert acc;

        Service__c svc = new Service__c(
            Name = 'aarav.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Detected_Type__c = 'Resume',
            Status__c = 'Queued',
            whatsappfrom__c = AUTH_PHONE
        );
        insert svc;

        Test.startTest();
        svc.Status__c = 'Completed';
        svc.Account__c = acc.Id;
        update svc;

        String liReply = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.TPL1","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"linkedin.com/in/aarav-mehta"}}]}}]}]}';
        initContext('POST', liReply, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(liReply) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assert(allSent.contains('Saved Aarav Mehta at '), allSent);
        System.assert(allSent.contains('Still need LinkedIn URL.'), allSent);
        System.assert(allSent.contains('All Good'), allSent);
        System.assert(allSent.contains('Sweet! Aarav Mehta now has LinkedIn URL'), allSent);
    }

    @IsTest
    static void test_strictMenuTypeValidation_resumeRejectsJd_andContentTextNoFiles() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        // 1. Resume selected -> JD submitted => IntakeRouter must reject before creating JD
        Service__c resChosenJdSent = new Service__c(
            Name = 'qa_jd.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = IntakeController.TYPE_RESUME,
            Status__c = IntakeRouter.STATUS_NEW,
            File_Checksum__c = 'chk-mismatch-1',
            whatsappfrom__c = AUTH_PHONE
        );
        insert resChosenJdSent;
        insert new ContentVersion(
            Title = 'qa_jd', PathOnClient = 'qa_jd.pdf',
            VersionData = Blob.valueOf('QA Engineer JD'), FirstPublishLocationId = resChosenJdSent.Id
        );

        // 2. Content Text selected -> file attached => rejected immediately at doPost
        insert new WhatsApp_Chat_Session__c(
            Phone_Digits__c = AiJson.digitsOnly(AUTH_PHONE),
            Selected_Type__c = 'Content Text',
            Expires_At__c = Datetime.now().addMinutes(30)
        );
        String fileInTextMode = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.TXTFILE1","from":"' + AUTH_PHONE
            + '","type":"document","document":{"id":"docTextMode","mime_type":"application/pdf","filename":"attached.pdf"}}]}}]}]}';

        Test.startTest();
        IntakeRouter.mockResponse = '{"documentType":"Job Description","confidence":0.95,"reason":"JD role"}';
        System.enqueueJob(new IntakeRouter(resChosenJdSent.Id));

        initContext('POST', fileInTextMode, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(fileInTextMode) });
        WhatsAppWebhook.doPost();

        // Also exercise onServiceAfterUpdate -> @future interactive mismatch reply directly in synchronous test scope
        Service__c directMismatch = new Service__c(
            Name = 'direct_jd.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = IntakeController.TYPE_RESUME,
            Detected_Type__c = IntakeController.TYPE_JD,
            Status__c = 'Queued',
            Acknowledged__c = false,
            whatsappfrom__c = AUTH_PHONE
        );
        insert directMismatch;
        directMismatch.Status__c = 'Rejected';
        update directMismatch;
        Test.stopTest();

        Service__c r1 = [SELECT Status__c, Detected_Type__c, File_Checksum__c FROM Service__c WHERE Id = :resChosenJdSent.Id];
        System.assertEquals('Rejected', r1.Status__c);
        System.assertEquals(IntakeController.TYPE_JD, r1.Detected_Type__c);
        System.assertEquals(null, r1.File_Checksum__c, 'Checksum should clear so user can resubmit under Job Description');

        System.assertEquals(0, [SELECT COUNT() FROM Service__c WHERE Name = 'attached.pdf'],
            'Content Text mode must not accept document attachments');

        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assert(allSent.contains('You selected *Resume*, but the content you sent appears to be a *Job Description*'), allSent);
        System.assert(allSent.contains('You selected *Content Text*, which accepts only pasted text'), allSent);
    }

    @IsTest
    static void test_strictMenuTypeValidation_jdRejectsResume() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        Service__c jdChosenResSent = new Service__c(
            Name = 'cand_cv.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = IntakeController.TYPE_JD,
            Status__c = IntakeRouter.STATUS_NEW,
            File_Checksum__c = 'chk-mismatch-2',
            whatsappfrom__c = AUTH_PHONE
        );
        Service__c directMismatch = new Service__c(
            Name = 'direct_cv.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Requested_Type__c = IntakeController.TYPE_JD,
            Detected_Type__c = IntakeController.TYPE_RESUME,
            Status__c = 'Queued',
            Acknowledged__c = false,
            whatsappfrom__c = AUTH_PHONE
        );
        insert new List<Service__c>{ jdChosenResSent, directMismatch };
        insert new ContentVersion(
            Title = 'cand_cv', PathOnClient = 'cand_cv.pdf',
            VersionData = Blob.valueOf('Candidate Resume'), FirstPublishLocationId = jdChosenResSent.Id
        );

        Test.startTest();
        IntakeRouter.mockResponse = '{"documentType":"Resume","confidence":0.95,"reason":"CV"}';
        System.enqueueJob(new IntakeRouter(jdChosenResSent.Id));
        directMismatch.Status__c = 'Rejected';
        update directMismatch;
        Test.stopTest();

        Service__c r2 = [SELECT Status__c, Detected_Type__c, File_Checksum__c FROM Service__c WHERE Id = :jdChosenResSent.Id];
        System.assertEquals('Rejected', r2.Status__c);
        System.assertEquals(IntakeController.TYPE_RESUME, r2.Detected_Type__c);
        System.assertEquals(null, r2.File_Checksum__c);

        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assert(allSent.contains('You selected *Job Description*, but the content you sent appears to be a *Resume*'), allSent);
    }

    @IsTest
    static void test_whatsappDeleteCreatedRecord_confirmAndCancelSafety() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        Id clientRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Direct_Customers').getRecordTypeId();
        Account clientAcc = new Account(Name = 'Nexora Technologies Pvt. Ltd.', RecordTypeId = clientRt);
        Account candAcc = new Account(
            Name = 'Rohan Kulkarni',
            RecordTypeId = candRt,
            Personal_Email__c = 'rohan@example.com'
        );
        insert new List<Account>{ clientAcc, candAcc };

        Contact candCt = new Contact(
            AccountId = candAcc.Id,
            FirstName = 'Rohan',
            LastName = 'Kulkarni',
            Email = 'rohan@example.com',
            Candidate_Contact__c = true
        );
        Opportunity opp = new Opportunity(
            Name = 'QA Testing Engineer',
            AccountId = clientAcc.Id,
            StageName = 'Discovery',
            CloseDate = Date.today().addDays(30)
        );
        insert new List<SObject>{ candCt, opp };

        Job_Description__c jd = new Job_Description__c(
            Name = 'QA Testing Engineer',
            Opportunity__c = opp.Id
        );
        insert jd;
        opp.JD_Lookup__c = jd.Id;
        update opp;

        Service__c jdSvc = new Service__c(
            Name = 'WhatsAppMessage.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Detected_Type__c = IntakeController.TYPE_JD,
            Status__c = 'Completed',
            Acknowledged__c = true,
            File_Checksum__c = 'jd-del-chk',
            Account__c = clientAcc.Id,
            Opportunity__c = opp.Id,
            Job_Description__c = jd.Id,
            whatsappfrom__c = AUTH_PHONE
        );
        Service__c candSvc = new Service__c(
            Name = 'rohan_cv.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Detected_Type__c = IntakeController.TYPE_RESUME,
            Status__c = 'Completed',
            Acknowledged__c = true,
            File_Checksum__c = 'cand-del-chk',
            Account__c = candAcc.Id,
            whatsappfrom__c = AUTH_PHONE
        );
        insert new List<Service__c>{ jdSvc, candSvc };

        String delMissing = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DEL0","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"delete Job Description : Nonexistent Role"}}]}}]}]}';
        String delJd = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DEL1","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"delete this Job Description : QA Testing Engineer"}}]}}]}]}';
        String cancelBtn = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DELC","from":"' + AUTH_PHONE
            + '","type":"interactive","interactive":{"type":"button_reply","button_reply":{"id":"'
            + WhatsAppWebhook.BTN_CANCEL + '","title":"Cancel"}}}]}}]}]}';
        String delJdAgain = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DEL2","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"delete this Job Description : QA Testing Engineer"}}]}}]}]}';
        String confirmBtn = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DELOK","from":"' + AUTH_PHONE
            + '","type":"interactive","interactive":{"type":"button_reply","button_reply":{"id":"'
            + WhatsAppWebhook.BTN_CONFIRM_DELETE + '","title":"Confirm Delete"}}}]}}]}]}';
        String delCand = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DEL3","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"delete Candidate : Rohan Kulkarni"}}]}}]}]}';
        String confirmText = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DEL4","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"confirm"}}]}}]}]}';

        Test.startTest();
        // 1. Unmatched record -> polite not found
        initContext('POST', delMissing, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(delMissing) });
        WhatsAppWebhook.doPost();

        // 2. Delete JD -> Cancel keeps record
        initContext('POST', delJd, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(delJd) });
        WhatsAppWebhook.doPost();
        initContext('POST', cancelBtn, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(cancelBtn) });
        WhatsAppWebhook.doPost();
        System.assertEquals(1, [SELECT COUNT() FROM Job_Description__c WHERE Id = :jd.Id], 'Cancel must keep JD');
        System.assertEquals(1, [SELECT COUNT() FROM Opportunity WHERE Id = :opp.Id], 'Cancel must keep Opportunity');

        // 3. Delete JD -> Confirm deletes JD & Opportunity, keeps Client Account
        initContext('POST', delJdAgain, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(delJdAgain) });
        WhatsAppWebhook.doPost();
        initContext('POST', confirmBtn, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(confirmBtn) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();

        // 3b. Clicking stale Cancel or stale Confirm Delete after confirmation says already completed/expired (not Cancelled)
        String staleCancelBtn = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DELC_STALE","from":"' + AUTH_PHONE
            + '","type":"interactive","interactive":{"type":"button_reply","button_reply":{"id":"'
            + WhatsAppWebhook.BTN_CANCEL + '","title":"Cancel"}}}]}}]}]}';
        initContext('POST', staleCancelBtn, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(staleCancelBtn) });
        WhatsAppWebhook.doPost();
        String staleConfirmBtn = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.DELOK_STALE","from":"' + AUTH_PHONE
            + '","type":"interactive","interactive":{"type":"button_reply","button_reply":{"id":"'
            + WhatsAppWebhook.BTN_CONFIRM_DELETE + '","title":"Confirm Delete"}}}]}}]}]}';
        initContext('POST', staleConfirmBtn, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(staleConfirmBtn) });
        WhatsAppWebhook.doPost();

        // 4. Delete Candidate -> Confirm via text deletes Account & Contact
        initContext('POST', delCand, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(delCand) });
        WhatsAppWebhook.doPost();
        initContext('POST', confirmText, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(confirmText) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Job_Description__c WHERE Id = :jd.Id]);
        System.assertEquals(0, [SELECT COUNT() FROM Opportunity WHERE Id = :opp.Id]);
        System.assertEquals(1, [SELECT COUNT() FROM Account WHERE Id = :clientAcc.Id], 'Shared Client Account must remain safe');
        System.assertEquals(0, [SELECT COUNT() FROM Account WHERE Id = :candAcc.Id]);
        System.assertEquals(0, [SELECT COUNT() FROM Contact WHERE Id = :candCt.Id]);

        Service__c jdSvcAfter = [SELECT Status__c, File_Checksum__c, Opportunity__c, Job_Description__c FROM Service__c WHERE Id = :jdSvc.Id];
        System.assertEquals('Rejected', jdSvcAfter.Status__c);
        System.assertEquals(null, jdSvcAfter.File_Checksum__c);
        System.assertEquals(null, jdSvcAfter.Opportunity__c);
        System.assertEquals(null, jdSvcAfter.Job_Description__c);

        WhatsApp_Chat_Session__c sessAfter = [
            SELECT Pending_Step__c, Pending_Service_Id__c
            FROM WhatsApp_Chat_Session__c
            WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE)
        ];
        System.assertEquals(null, sessAfter.Pending_Step__c);
        System.assertEquals(null, sessAfter.Pending_Service_Id__c);

        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assert(allSent.contains('couldn\'t find a recent record'), allSent);
        System.assert(allSent.contains('permanently delete'), allSent);
        System.assert(allSent.contains('nothing was deleted'), allSent);
        System.assert(allSent.contains('has been deleted from Salesforce'), allSent);
        System.assert(allSent.contains('That action is already completed or expired'), allSent);
        System.assert(allSent.contains('That delete confirmation has already been completed or expired'), allSent);
        System.assert(!allSent.contains('Cancelled. Send a Resume'), 'Stale Cancel must not reply Cancelled: ' + allSent);
    }

    @IsTest
    static void test_linkedInValidationRules_andExplicitLateUpdate() {
        User authUser = getAuthorizedUser();
        WhatsAppMockCallout mock = new WhatsAppMockCallout();
        Test.setMock(HttpCalloutMock.class, mock);

        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();

        // Blank LinkedIn must be accepted so it can be updated later
        Account blankAcc = new Account(Name = 'Pavina', RecordTypeId = candRt, Personal_Email__c = 'pavina22@gmail.com');
        insert blankAcc;
        Contact ct = new Contact(
            AccountId = blankAcc.Id, FirstName = 'Pavina', LastName = 'Candidate',
            Email = 'pavina22@gmail.com', Personal_Email__c = 'pavina22@gmail.com',
            Candidate_Contact__c = true
        );
        insert ct;

        // Invalid URLs rejected by Salesforce Validation Rule on Account & Contact
        for (String badUrl : new List<String>{
            'https://www.linkedin.com/company/abc/',
            'https://google.com',
            'linkedin.com/invalid'
        }) {
            Boolean failed = false;
            try {
                update new Account(Id = blankAcc.Id, LinkedIn__c = badUrl);
            } catch (DmlException e) {
                failed = true;
            }
            System.assertEquals(true, failed, 'Salesforce Validation Rule must reject: ' + badUrl);
        }

        // Completed resume from > 30 mins ago: explicit "Update linkedin : ..." must still update cleanly
        Service__c svc = new Service__c(
            Name = 'Pavina_QA_Resume.pdf',
            OwnerId = authUser.Id,
            Source_Channel__c = 'WhatsApp',
            Detected_Type__c = IntakeController.TYPE_RESUME,
            Status__c = 'Completed',
            Acknowledged__c = true,
            Account__c = blankAcc.Id,
            whatsappfrom__c = AUTH_PHONE
        );
        insert svc;

        String badCompanyMsg = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.LI1","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"Update linkedin : https://www.linkedin.com/company/abc/"}}]}}]}]}';
        String badGoogleMsg = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.LI2","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"Update linkedin : https://google.com"}}]}}]}]}';
        String badSlugMsg = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.LI3","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"Update linkedin : linkedin.com/invalid"}}]}}]}]}';
        String validUpdateMsg = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.LI4","from":"' + AUTH_PHONE
            + '","type":"text","text":{"body":"Update linkedin : linkedin.com/in/pavina-22-demo"}}]}}]}]}';

        Test.startTest();
        initContext('POST', badCompanyMsg, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(badCompanyMsg) });
        WhatsAppWebhook.doPost();
        initContext('POST', badGoogleMsg, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(badGoogleMsg) });
        WhatsAppWebhook.doPost();
        initContext('POST', badSlugMsg, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(badSlugMsg) });
        WhatsAppWebhook.doPost();
        initContext('POST', validUpdateMsg, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(validUpdateMsg) });
        WhatsAppWebhook.doPost();
        Test.getEventBus().deliver();
        Test.stopTest();

        Account accAfter = [SELECT LinkedIn__c FROM Account WHERE Id = :blankAcc.Id];
        Contact ctAfter = [SELECT LinkedIn__c FROM Contact WHERE Id = :ct.Id];
        System.assertEquals('https://linkedin.com/in/pavina-22-demo', accAfter.LinkedIn__c);
        System.assertEquals('https://linkedin.com/in/pavina-22-demo', ctAfter.LinkedIn__c);

        String allSent = String.join(mock.capturedPostBodies, '\n');
        System.assert(allSent.contains('personal LinkedIn profile URL'), allSent);
        System.assert(allSent.contains('LinkedIn URL'), allSent);
    }

    @IsTest
    static void test_whatsAppPhotoAutoRenamesToCandidateName() {
        Id svcId = IntakeTestData.newIntake('Resume', 'WhatsAppImage.jpeg', 'img-bytes-rename-1');
        CandidateCreationPrompt.mockResponse = IntakeTestData.resumeJson('Vignesh Balaji', 'vignesh.rename@example.com', '9876500099');
        Test.startTest();
        System.enqueueJob(new IntakeProcessor(svcId));
        Test.stopTest();

        Service__c svc = [SELECT Name, Status__c, Account__c FROM Service__c WHERE Id = :svcId];
        System.assertEquals('Completed', svc.Status__c);
        System.assertEquals('Vignesh_Balaji.jpeg', svc.Name);
        Account acc = [SELECT FileName__c FROM Account WHERE Id = :svc.Account__c];
        System.assertEquals('Vignesh_Balaji.jpeg', acc.FileName__c);
    }

    @IsTest
    static void test_voiceToAction_createUpdateDeleteResumeAndJd_withoutGreeting() {
        String voiceWebhook = '{"entry":[{"changes":[{"value":{"messages":[{"id":"wamid.VOICE1","from":"' + AUTH_PHONE
            + '","type":"audio","audio":{"id":"aud1","mime_type":"audio/ogg; codecs=opus"}}]}}]}]}';

        Test.setMock(HttpCalloutMock.class, new WhatsAppMockCallout());
        Test.startTest();
        initContext('POST', voiceWebhook, new Map<String, String>{ 'X-Hub-Signature-256' => signBody(voiceWebhook) });
        WhatsAppWebhook.doPost();

        Service__c voiceSvc = [SELECT Id, Name, Status__c, whatsappfrom__c, Detected_Type__c FROM Service__c WHERE Name = 'WhatsAppVoice.ogg' LIMIT 1];
        System.assertEquals('WhatsAppVoice.ogg', voiceSvc.Name);

        // 1. Voice Create Resume (no Hi/Hey)
        WhatsAppVoiceService.VoiceAnalysis vaResume = new WhatsAppVoiceService.VoiceAnalysis();
        vaResume.transcript = 'Create a resume for Karthik Raja, email karthik.voice@example.com, phone 9876511223, 3 years experience in Apex';
        vaResume.intent = 'create_resume';
        vaResume.humanReply = 'All set! Saved Karthik Raja.';
        vaResume.candidateData = new Map<String, Object>{
            'name' => 'Karthik Raja',
            'email' => 'karthik.voice@example.com',
            'phone' => '9876511223',
            'experience' => '3 years',
            'skills' => new List<Object>{ new Map<String, Object>{ 'name' => 'Apex', 'proficiency' => 'Intermediate', 'Category' => 'Technical' } }
        };
        WhatsAppVoiceService.executeVoiceAction(voiceSvc, vaResume, null);
        // Step 1: Preview saved in Needs Review awaiting confirmation
        System.assertEquals(IntakeProcessor.STATUS_NEEDS_REVIEW, [SELECT Status__c FROM Service__c WHERE Id = :voiceSvc.Id].Status__c);
        WhatsApp_Chat_Session__c vcSess = [SELECT Id, Phone_Digits__c, Pending_Step__c, Pending_Service_Id__c, Expires_At__c FROM WhatsApp_Chat_Session__c WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE) LIMIT 1];
        System.assertEquals(WhatsAppWebhook.STEP_VOICE_CONFIRM, vcSess.Pending_Step__c);

        // Step 2: Confirm creates the Candidate
        WhatsAppVoiceService.executeConfirmedVoiceAction([SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, whatsappfrom__c FROM Service__c WHERE Id = :voiceSvc.Id], vcSess);
        Service__c afterResume = [SELECT Status__c, Detected_Type__c, Account__c FROM Service__c WHERE Id = :voiceSvc.Id];
        System.assertEquals('Completed', afterResume.Status__c);
        System.assertEquals('Resume', afterResume.Detected_Type__c);
        System.assertNotEquals(null, afterResume.Account__c);

        // 2. Voice Update Candidate LinkedIn (Preview -> Confirm)
        Service__c updSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VOICE2');
        insert updSvc;
        WhatsAppVoiceService.VoiceAnalysis vaUpd = new WhatsAppVoiceService.VoiceAnalysis();
        vaUpd.transcript = 'Update Karthik Raja LinkedIn to linkedin.com/in/karthik-raja';
        vaUpd.intent = 'update_candidate';
        vaUpd.targetName = 'Karthik Raja';
        vaUpd.updateFields = new Map<String, Object>{ 'linkedin' => 'linkedin.com/in/karthik-raja' };
        WhatsAppVoiceService.executeVoiceAction(updSvc, vaUpd, null);
        WhatsAppVoiceService.executeConfirmedVoiceAction([SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, whatsappfrom__c FROM Service__c WHERE Id = :updSvc.Id], null);
        Account accUpd = [SELECT LinkedIn__c FROM Account WHERE Id = :afterResume.Account__c];
        System.assertEquals('https://linkedin.com/in/karthik-raja', accUpd.LinkedIn__c);

        // 3. Voice Create JD (Preview -> Confirm)
        Service__c jdSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VOICE3');
        insert jdSvc;
        WhatsAppVoiceService.VoiceAnalysis vaJd = new WhatsAppVoiceService.VoiceAnalysis();
        vaJd.transcript = 'Create a job description for Senior Apex Developer at Infosys, 5 years experience';
        vaJd.intent = 'create_jd';
        vaJd.humanReply = 'Created the Senior Apex Developer JD for Infosys.';
        vaJd.jobData = new Map<String, Object>{
            'companyName' => 'Infosys',
            'opportunityName' => 'Senior Apex Developer',
            'title' => 'Senior Apex Developer',
            'experience' => '5',
            'ar' => '1',
            'skillsRequired' => 'Apex, LWC'
        };
        WhatsAppVoiceService.executeVoiceAction(jdSvc, vaJd, null);
        WhatsAppVoiceService.executeConfirmedVoiceAction([SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, whatsappfrom__c FROM Service__c WHERE Id = :jdSvc.Id], null);
        Service__c afterJd = [SELECT Status__c, Detected_Type__c, Opportunity__c FROM Service__c WHERE Id = :jdSvc.Id];
        System.assertEquals('Completed', afterJd.Status__c);
        System.assertEquals('Job Description', afterJd.Detected_Type__c);
        System.assertNotEquals(null, afterJd.Opportunity__c);

        // 4. Voice Delete lookup
        Service__c delSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VOICE4');
        insert delSvc;
        WhatsAppVoiceService.VoiceAnalysis vaDel = new WhatsAppVoiceService.VoiceAnalysis();
        vaDel.transcript = 'Delete Karthik Raja';
        vaDel.intent = 'delete_record';
        vaDel.targetType = 'Resume';
        vaDel.targetName = 'Karthik Raja';
        WhatsAppVoiceService.executeVoiceAction(delSvc, vaDel, null);
        WhatsApp_Chat_Session__c sess = [SELECT Pending_Step__c, Pending_Service_Id__c FROM WhatsApp_Chat_Session__c WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE) LIMIT 1];
        System.assertEquals('confirm_delete', sess.Pending_Step__c);
        System.assertEquals(afterResume.Account__c, [SELECT Account__c FROM Service__c WHERE Id = :sess.Pending_Service_Id__c].Account__c);

        // 5. Voice Update JD (Preview -> Confirm) & Chat
        Service__c jdUpdSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VOICE5');
        insert jdUpdSvc;
        WhatsAppVoiceService.VoiceAnalysis vaJdUpd = new WhatsAppVoiceService.VoiceAnalysis();
        vaJdUpd.transcript = 'Update Senior Apex Developer location to Chennai and openings to 3';
        vaJdUpd.intent = 'update_jd';
        vaJdUpd.targetName = 'Senior Apex Developer';
        vaJdUpd.updateFields = new Map<String, Object>{ 'preferredLocation' => 'Chennai', 'ar' => '3' };
        WhatsAppVoiceService.executeVoiceAction(jdUpdSvc, vaJdUpd, null);
        WhatsAppVoiceService.executeConfirmedVoiceAction([SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, whatsappfrom__c FROM Service__c WHERE Id = :jdUpdSvc.Id], null);
        Opportunity oppUpd = [SELECT Job_Location__c, Resource_Needed__c FROM Opportunity WHERE Id = :afterJd.Opportunity__c];
        System.assertEquals('Chennai', oppUpd.Job_Location__c);
        System.assertEquals(3, oppUpd.Resource_Needed__c);

        // 6. Voice Intent parser, helper & transcription mock
        System.assertEquals(true, WhatsAppVoiceService.isVoiceFileName('WhatsAppVoice.ogg'));
        System.assertEquals(false, WhatsAppVoiceService.isVoiceFileName('resume.pdf'));
        WhatsAppVoiceService.mockTranscript = 'Hi there';
        WhatsAppVoiceService.mockIntentJson = '{"intent":"chat","humanReply":"Hey! How can I help?"}';
        System.assertEquals('Hi there', WhatsAppVoiceService.transcribeAudio(Blob.valueOf('audio'), 'voice.ogg', 'audio/ogg'));
        WhatsAppVoiceService.VoiceAnalysis vaChat = WhatsAppVoiceService.analyzeVoiceIntent('Hi there', null);
        System.assertEquals('chat', vaChat.intent);
        Service__c chatSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VOICE6');
        insert chatSvc;
        WhatsAppVoiceService.executeVoiceAction(chatSvc, vaChat, null);
        System.assertEquals('Completed', [SELECT Status__c FROM Service__c WHERE Id = :chatSvc.Id].Status__c);
        Test.stopTest();
    }

    private class VoiceGroqMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            if (req.getEndpoint().contains('/audio/transcriptions')) {
                res.setBody('{"text":"Create a resume for Meena"}');
            } else if (req.getEndpoint().contains('/chat/completions')) {
                res.setBody('{"choices":[{"message":{"content":"{\\"intent\\":\\"create_resume\\",\\"humanReply\\":\\"Got it!\\",\\"candidateData\\":{\\"name\\":\\"Meena\\"}}"}}]}');
            } else {
                res.setBody('{"messages":[{"id":"wamid.out"}]}');
            }
            return res;
        }
    }

    @IsTest
    static void test_voiceServiceCalloutsAndEdgeBranches() {
        Test.setMock(HttpCalloutMock.class, new VoiceGroqMock());
        Test.startTest();
        String tx = WhatsAppVoiceService.transcribeAudio(Blob.valueOf('oggdata'), 'WhatsAppVoice.ogg', 'audio/ogg');
        System.assertEquals('Create a resume for Meena', tx);
        WhatsAppVoiceService.VoiceAnalysis va = WhatsAppVoiceService.analyzeVoiceIntent(tx, null);
        System.assertEquals('create_resume', va.intent);

        Service__c nrSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VNR');
        insert nrSvc;
        WhatsAppVoiceService.executeVoiceAction(nrSvc, va, null);
        WhatsAppVoiceService.executeConfirmedVoiceAction([SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, whatsappfrom__c FROM Service__c WHERE Id = :nrSvc.Id], null);
        System.assertEquals(IntakeProcessor.STATUS_NEEDS_REVIEW, [SELECT Status__c FROM Service__c WHERE Id = :nrSvc.Id].Status__c);

        // Voice follow-up for missing contact details merges into pending candidate
        WhatsApp_Chat_Session__c pendSess = [SELECT Id, Phone_Digits__c, Pending_Service_Id__c, Pending_Step__c, Expires_At__c FROM WhatsApp_Chat_Session__c WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE) LIMIT 1];
        Service__c followSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VFOLLOW');
        insert followSvc;
        WhatsAppVoiceService.VoiceAnalysis vaFollow = new WhatsAppVoiceService.VoiceAnalysis();
        vaFollow.intent = 'create_resume';
        vaFollow.candidateData = new Map<String, Object>{ 'email' => 'meena.voice@example.com', 'phone' => '9876543219' };
        WhatsAppVoiceService.executeVoiceAction(followSvc, vaFollow, pendSess);
        Test.getEventBus().deliver();
        System.assertEquals('Completed', [SELECT Status__c FROM Service__c WHERE Id = :followSvc.Id].Status__c);

        Service__c ncSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VNC');
        insert ncSvc;
        WhatsAppVoiceService.VoiceAnalysis vaJdNoCo = new WhatsAppVoiceService.VoiceAnalysis();
        vaJdNoCo.transcript = 'Create JD for Java Dev';
        vaJdNoCo.intent = 'create_jd';
        vaJdNoCo.jobData = new Map<String, Object>{ 'title' => 'Java Dev', 'opportunityName' => 'Java Dev', 'skillsRequired' => 'Java, Spring Boot', 'experience' => '3' };
        WhatsAppVoiceService.executeVoiceAction(ncSvc, vaJdNoCo, null);
        WhatsAppVoiceService.executeConfirmedVoiceAction([SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, whatsappfrom__c FROM Service__c WHERE Id = :ncSvc.Id], null);
        System.assertEquals(IntakeProcessor.STATUS_NEEDS_REVIEW, [SELECT Status__c FROM Service__c WHERE Id = :ncSvc.Id].Status__c);

        Service__c missSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VMISS');
        insert missSvc;
        WhatsAppVoiceService.VoiceAnalysis vaMiss = new WhatsAppVoiceService.VoiceAnalysis();
        vaMiss.intent = 'update_candidate';
        vaMiss.targetName = 'NoSuchCandidateXYZ';
        WhatsAppVoiceService.executeVoiceAction(missSvc, vaMiss, null);
        WhatsAppVoiceService.executeConfirmedVoiceAction([SELECT Id, Name, Status__c, Detected_Type__c, Requested_Type__c, AI_Response__c, whatsappfrom__c FROM Service__c WHERE Id = :missSvc.Id], null);
        System.assertEquals('Rejected', [SELECT Status__c FROM Service__c WHERE Id = :missSvc.Id].Status__c);

        // Voice correction & Cancel on voice_confirm
        Service__c corrSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VCORR');
        insert corrSvc;
        WhatsAppVoiceService.executeVoiceAction(corrSvc, va, null);
        WhatsApp_Chat_Session__c corrSess = [SELECT Id, Phone_Digits__c, Pending_Service_Id__c, Pending_Step__c, Expires_At__c FROM WhatsApp_Chat_Session__c WHERE Phone_Digits__c = :AiJson.digitsOnly(AUTH_PHONE) LIMIT 1];
        WhatsAppVoiceService.VoiceAnalysis vaCancel = new WhatsAppVoiceService.VoiceAnalysis();
        vaCancel.transcript = 'cancel';
        vaCancel.intent = 'chat';
        Service__c cancelVoiceSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VCANC');
        insert cancelVoiceSvc;
        WhatsAppVoiceService.executeVoiceAction(cancelVoiceSvc, vaCancel, corrSess);
        System.assertEquals('Rejected', [SELECT Status__c FROM Service__c WHERE Id = :corrSvc.Id].Status__c);

        System.enqueueJob(new WhatsAppVoiceService.SendReplyQueueable(AUTH_PHONE, 'Hello from voice assistant', null));

        // 7. Voice Org Queries (Closed Won Opportunities, Account lookup, Org Summary)
        Id clientRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Direct_Customers').getRecordTypeId();
        Account wonClient = new Account(Name = 'Won Client Pvt Ltd', RecordTypeId = clientRt);
        insert wonClient;
        Opportunity wonOpp = new Opportunity(
            Name = 'Closed Won Voice Deal',
            AccountId = wonClient.Id,
            StageName = 'Closed Won',
            CloseDate = Date.today(),
            Job_Location__c = 'Chennai'
        );
        insert wonOpp;

        Service__c qOppSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VQOPP');
        insert qOppSvc;
        WhatsAppVoiceService.VoiceAnalysis vaQOpp = new WhatsAppVoiceService.VoiceAnalysis();
        vaQOpp.intent = 'query_org';
        vaQOpp.querySpec = new Map<String, Object>{ 'objectType' => 'Opportunity', 'stageFilter' => 'Closed Won' };
        WhatsAppVoiceService.executeVoiceAction(qOppSvc, vaQOpp, null);
        System.assertEquals('Completed', [SELECT Status__c FROM Service__c WHERE Id = :qOppSvc.Id].Status__c);

        Service__c qAccSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VQACC');
        insert qAccSvc;
        WhatsAppVoiceService.VoiceAnalysis vaQAcc = new WhatsAppVoiceService.VoiceAnalysis();
        vaQAcc.intent = 'query_org';
        vaQAcc.querySpec = new Map<String, Object>{ 'objectType' => 'Account', 'nameFilter' => 'Won Client' };
        WhatsAppVoiceService.executeVoiceAction(qAccSvc, vaQAcc, null);
        System.assertEquals('Completed', [SELECT Status__c FROM Service__c WHERE Id = :qAccSvc.Id].Status__c);

        Service__c qSumSvc = new Service__c(Name = 'WhatsAppVoice.ogg', Status__c = 'New', Source_Channel__c = WhatsAppWebhook.CHANNEL, whatsappfrom__c = AUTH_PHONE, Request_Key__c = 'wamid.VQSUM');
        insert qSumSvc;
        WhatsAppVoiceService.VoiceAnalysis vaQSum = new WhatsAppVoiceService.VoiceAnalysis();
        vaQSum.intent = 'query_org';
        vaQSum.querySpec = new Map<String, Object>{ 'objectType' => 'Summary' };
        WhatsAppVoiceService.executeVoiceAction(qSumSvc, vaQSum, null);
        System.assertEquals('Completed', [SELECT Status__c FROM Service__c WHERE Id = :qSumSvc.Id].Status__c);
        Test.stopTest();
    }

    @IsTest
    static void test_rejectionOmitsAllSetAndPlaceholderCompanyAsksClient() {
        ensureTestSettings();
        Map<String, String> previews = WhatsAppWebhook.previewReplies();
        System.assert(!previews.get('rejected').startsWith('All set'), 'Rejection reply must not say All set');

        Service__c jdSvc = new Service__c(
            Name = 'NoClientJD.pdf',
            Status__c = 'Queued',
            Source_Channel__c = WhatsAppWebhook.CHANNEL,
            Requested_Type__c = IntakeController.TYPE_JD,
            Detected_Type__c = IntakeController.TYPE_JD,
            whatsappfrom__c = AUTH_PHONE
        );
        insert jdSvc;
        String aiJson = '{"documentType":"Job Description","jobs":[{"jobDescription":{"title":"Salesforce Architect","companyName":"Not specified","location":"Chennai","skillsRequired":["Apex"],"keyResponsibilities":["Design scalable Salesforce architecture"],"qualifications":"8+ years Salesforce"}}]}';
        Boolean threwNeedsCompany = false;
        try {
            JobDescriptionCreationController.process(aiJson, jdSvc.Id, true);
        } catch (IntakeProcessor.NeedsCompanyException e) {
            threwNeedsCompany = true;
        }
        System.assertEquals(true, threwNeedsCompany, 'Placeholder company name should trigger NeedsCompanyException');
    }
}