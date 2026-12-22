/**
 * Tests for the WhatsApp Configuration tab: WhatsAppConfigController, WhatsApp_Setting__mdt overrides in
 * WhatsAppUtils & WhatsAppWebhook, preview generation, Meta diagnostics, user phone directory, and history.
 */
@IsTest
private class WhatsAppConfigControllerTest {

    private class MetaMockCallout implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            res.setHeader('facebook-api-version', 'v21.0');
            String ep = req.getEndpoint();
            if (ep.contains('/debug_token')) {
                res.setBody('{"data":{"app_id":"1367258445362752","type":"SYSTEM_USER","application":"Salesforce-WP","is_valid":true,"expires_at":0,"scopes":["whatsapp_business_messaging","whatsapp_business_management","business_management"]}}');
            } else if (ep.contains('/me/businesses')) {
                res.setBody('{"data":[{"id":"9988776655","name":"Quadrobay Business"}]}');
            } else if (ep.contains('owned_whatsapp_business_accounts')) {
                res.setBody('{"data":[{"id":"1363367269107003","name":"Quadrobay Sandbox WABA","phone_numbers":{"data":[{"id":"1438667399338681","display_phone_number":"+1 555-160-2331","verified_name":"Quadrobay","quality_rating":"GREEN"}]}}]}');
            } else if (ep.contains('/subscribed_apps')) {
                res.setBody(req.getMethod() == 'POST' ? '{"success":true}' : '{"data":[{"whatsapp_business_api_data":{"id":"1367258445362752","name":"Salesforce-WP"}}]}');
            } else if (ep.contains('/subscriptions')) {
                res.setBody('{"success":true}');
            } else if (ep.contains('/oauth/access_token')) {
                res.setBody('{"access_token":"LONG_LIVED_META_OAUTH_TOKEN_XYZ123","token_type":"bearer"}');
            } else if (ep.contains('/app?')) {
                res.setBody('{"id":"1367258445362752","name":"Salesforce-WP"}');
            } else if (req.getMethod() == 'GET' && ep.contains('phone_numbers')) {
                res.setBody('{"id":"1363367269107003","name":"Quadrobay Sandbox WABA","phone_numbers":{"data":[{"id":"1438667399338681","display_phone_number":"+1 555-160-2331","verified_name":"Quadrobay","quality_rating":"GREEN"}]}}');
            } else if (req.getMethod() == 'GET') {
                res.setBody('{"display_phone_number":"+1 555-160-2331","verified_name":"Quadrobay","quality_rating":"GREEN"}');
            } else {
                res.setBody('{"messages":[{"id":"wamid.TEST"}]}');
            }
            return res;
        }
    }

    @IsTest
    static void getConfigReturnsAllSectionsAndChecks() {
        WhatsAppConfigController.permissionOverride = true;
        Test.startTest();
        WhatsAppConfigController.Config c = WhatsAppConfigController.getConfig();
        Test.stopTest();

        System.assertEquals(true, c.canEdit);
        System.assertNotEquals(null, c.connectionInfo);
        System.assertNotEquals(null, c.webhookUrl);
        Set<String> sections = new Set<String>();
        for (WhatsAppConfigController.Field f : c.fields) sections.add(f.section);
        for (String sec : new List<String>{ 'general', 'senders', 'files', 'retry', 'replies', 'wording', 'connection' }) {
            System.assert(sections.contains(sec), 'Missing section: ' + sec);
        }
        System.assert(!c.checks.isEmpty(), 'Health checks should be populated');
        System.assertNotEquals(null, c.retryJob.get('wantedCron'));
    }

    @IsTest
    static void previewSupportsBuiltInAndCustomWording() {
        WhatsAppUtils.cachedSetting = null;
        Map<String, String> builtIn = WhatsAppConfigController.getPreview();
        System.assert(builtIn.get('receipt').contains('Priya_Resume.pdf'));
        System.assert(builtIn.get('ok').contains('\nCreated Candidate: Priya Sharma - '));
        System.assert(!builtIn.get('ok').contains('OK:'));
        System.assert(builtIn.get('duplicate').contains('No new records were created.\n\nCandidate: Priya Sharma - '));
        System.assert(!builtIn.get('duplicate').contains('ALREADY EXISTS:'));
        System.assert(builtIn.get('rejected').startsWith('Images are not supported.'));
        System.assert(!builtIn.get('rejected').contains('All set'));
        System.assert(!builtIn.get('rejected').contains('NOT CREATED:'));
        System.assert(!builtIn.get('ok').contains('Please do not reply'));

        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
            Use_Custom_Wording__c = true,
            Receipt_Document_Text__c = 'Custom receipt for {0}.',
            Final_Intro_Text__c = 'Custom intro line.',
            Final_Footer_Text__c = 'Custom footer line.'
        );
        Map<String, String> custom = WhatsAppConfigController.getPreview();
        System.assertEquals('Custom receipt for Priya_Resume.pdf.', custom.get('receipt'));
        System.assert(custom.get('ok').startsWith('Custom intro line.'), custom.get('ok'));
        System.assert(custom.get('ok').endsWith('Custom footer line.'), custom.get('ok'));
    }

    @IsTest
    static void viewersCannotEditOrRunDiagnostics() {
        WhatsAppConfigController.permissionOverride = false;
        System.assertEquals(false, WhatsAppConfigController.getConfig().canEdit);

        try {
            WhatsAppConfigController.saveFields('setting', new Map<String, Object>{ 'Max_Retries__c' => 3 }, null, 'Automatic retries');
            System.assert(false, 'Expected read-only exception');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Manage WhatsApp Configuration'), e.getMessage());
        }

        try {
            WhatsAppConfigController.updateUserPhone(UserInfo.getUserId(), '9999900000');
            System.assert(false, 'Expected read-only exception');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Manage WhatsApp Configuration'));
        }
    }

    @IsTest
    static void saveAllValidatesMasksSecretsAndSupportsRestore() {
        WhatsAppConfigController.permissionOverride = true;
        Intake_Setting__mdt cur = Intake_Setting__mdt.getInstance('Default');
        Decimal beforeRetries = cur != null ? cur.Max_Retries__c : 2;
        Integer newRetries = (beforeRetries == 4) ? 3 : 4;

        String groupId = WhatsAppConfigController.saveAll(
            new Map<String, Object>{
                'Display_Phone_Number__c' => '+91 98765 00001',
                'Access_Token__c' => 'EAAT_FAKE_TEST_TOKEN_1234567890'
            },
            new Map<String, Object>{ 'Max_Retries__c' => newRetries },
            null,
            new Map<String, Object>{ 'Max_Retries__c' => beforeRetries },
            'Meta & webhook'
        );

        List<Intake_Config_Change__c> logs = [
            SELECT Id, Setting_Key__c, Old_Value__c, New_Value__c, Status__c
            FROM Intake_Config_Change__c
            WHERE Change_Group__c = :groupId
        ];
        System.assertEquals(3, logs.size());
        Id tokenChangeId;
        Id retriesChangeId;
        for (Intake_Config_Change__c l : logs) {
            System.assertEquals('Applying', l.Status__c);
            if (l.Setting_Key__c.endsWith('.Access_Token__c')) {
                System.assertEquals('****7890', l.New_Value__c, 'Secrets must be masked in audit log');
                tokenChangeId = l.Id;
            }
            if (l.Setting_Key__c.endsWith('.Max_Retries__c')) {
                retriesChangeId = l.Id;
            }
        }

        // Second save blocked while first is Applying
        try {
            WhatsAppConfigController.saveFields('setting', new Map<String, Object>{ 'Max_Retries__c' => 1 }, null, 'Retries');
            System.assert(false, 'Expected applying lock error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('still being applied'));
        }

        // Secret cannot be restored directly from history
        for (Intake_Config_Change__c l : logs) l.Status__c = 'Applied';
        update logs;
        try {
            WhatsAppConfigController.restoreChange(tokenChangeId);
            System.assert(false, 'Expected secret restore refusal');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Masked secrets'));
        }

        // Non-secret change restores cleanly (insert an Applied record whose Old_Value__c differs from current CMDT)
        Intake_Config_Change__c hist = new Intake_Config_Change__c(
            Section__c = 'WhatsApp: Processing',
            Setting__c = 'Number of automatic retries',
            Setting_Key__c = 'Intake_Setting.Default.Max_Retries__c',
            Old_Value__c = String.valueOf(newRetries),
            New_Value__c = String.valueOf(beforeRetries),
            Status__c = 'Applied'
        );
        insert hist;
        String restoreGroup = WhatsAppConfigController.restoreChange(hist.Id);
        System.assertNotEquals(null, restoreGroup);

        // Clear Applying rows and test validation failures
        delete [SELECT Id FROM Intake_Config_Change__c WHERE Status__c = 'Applying'];
        try {
            WhatsAppConfigController.saveAll(
                new Map<String, Object>{ 'Receipt_Document_Text__c' => 'Missing placeholder' },
                new Map<String, Object>{ 'Max_Retries__c' => 99, 'Acknowledgement_Domains__c' => 'bad domain', 'Allowed_Extensions__c' => 'exe' },
                null, null, 'Validation'
            );
            System.assert(false, 'Expected validation error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('{0}'));
            System.assert(e.getMessage().contains('at most'));
        }
    }

    @IsTest
    static void userPhoneUpdateMetaDiagnosticsAndRetryJob() {
        WhatsAppConfigController.permissionOverride = true;
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
            WhatsApp_Enabled__c = true,
            Meta_App_Id__c = '1367258445362752',
            WABA_Id__c = '1363367269107003',
            Phone_Number_Id__c = '1438667399338681',
            Access_Token__c = 'TEST_ACTIVE_TOKEN',
            App_Secret__c = 'TEST_APP_SECRET',
            Verify_Token__c = 'TEST_VERIFY',
            Graph_API_Version__c = 'v21.0'
        );
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        String suffix = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(
            FirstName = 'WA',
            LastName = 'ConfigTest',
            Alias = 'wacfg',
            Email = 'wa.cfg.' + suffix + '@quadrobay.com',
            Username = 'wa.cfg.' + suffix + '@quadrobay.com.test',
            ProfileId = p.Id,
            TimeZoneSidKey = 'Asia/Kolkata',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            IsActive = true
        );
        insert u;

        WhatsAppConfigController.updateUserPhone(u.Id, '+91 98765 12345');
        System.assertEquals('+91 98765 12345', [SELECT MobilePhone FROM User WHERE Id = :u.Id].MobilePhone);

        Test.setMock(HttpCalloutMock.class, new MetaMockCallout());
        Test.startTest();
        Map<String, Object> conn = WhatsAppConfigController.testMetaConnection();
        Map<String, Object> draftConn = WhatsAppConfigController.verifyDraftMetaConnection('888777666555', 'DRAFT_TOKEN', 'v21.0', '1367258445362752');
        Map<String, Object> draftBadApp = WhatsAppConfigController.verifyDraftMetaConnection('888777666555', 'DRAFT_TOKEN', 'v21.0', '999999999999');
        Map<String, Object> wabaRes = WhatsAppConfigController.fetchWabaAccountDetails('1363367269107003', 'DRAFT_TOKEN', 'v21.0');
        Map<String, Object> ping = WhatsAppConfigController.sendTestWhatsApp('919876512345');
        Integer restarted = WhatsAppConfigController.retryJob('runNow');
        Test.stopTest();

        System.assertEquals(true, conn.get('ok'));
        System.assertEquals('Quadrobay', conn.get('verifiedName'));
        System.assertEquals(true, draftConn.get('ok'));
        System.assertEquals('888777666555', draftConn.get('phoneId'));
        System.assertEquals('v21.0', draftConn.get('apiVersion'));
        System.assertEquals('1367258445362752', draftConn.get('appId'));
        System.assertEquals(false, draftBadApp.get('ok'));
        System.assert(((String) draftBadApp.get('error')).contains('Meta App ID mismatch'));
        System.assertEquals(true, wabaRes.get('ok'));
        System.assertEquals('Quadrobay Sandbox WABA', wabaRes.get('wabaName'));
        System.assertEquals(1, ((List<Map<String, Object>>) wabaRes.get('phoneNumbers')).size());
        System.assertEquals(true, ping.get('ok'));
        System.assertEquals(200, ping.get('statusCode'));
        System.assertEquals(0, restarted);
    }

    @IsTest
    static void webhookAndUtilsRespectCustomSettingOverrides() {
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
            Account_Label__c = 'Production Meta',
            Meta_App_Id__c = '1367258445362752',
            WABA_Id__c = '222333444555',
            Graph_API_Version__c = 'v21.0',
            Phone_Number_Id__c = '999888777666',
            Access_Token__c = 'CUSTOM_TOKEN_OVERRIDE',
            App_Secret__c = 'CUSTOM_SECRET',
            Verify_Token__c = 'CUSTOM_VERIFY'
        );
        System.assertEquals('CUSTOM_TOKEN_OVERRIDE', WhatsAppUtils.resolveAccessToken());
        System.assertEquals('999888777666', WhatsAppUtils.resolvePhoneId());
        System.assertEquals('1367258445362752', WhatsAppUtils.resolveAppId());
        System.assertEquals('222333444555', WhatsAppUtils.resolveWabaId());
        System.assertEquals('v21.0', WhatsAppUtils.resolveApiVersion());

        WhatsAppConfigController.permissionOverride = true;
        try {
            WhatsAppConfigController.saveFields('whatsapp', new Map<String, Object>{ 'Graph_API_Version__c' => 'badver' }, null, 'Facebook / Meta account');
            System.assert(false, 'Expected version validation error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('v20.0'), e.getMessage());
        }

        String accGroup = WhatsAppConfigController.saveAll(
            new Map<String, Object>{
                'Account_Label__c' => 'New Client Meta',
                'WABA_Id__c' => '111222333444',
                'Graph_API_Version__c' => 'v22.0'
            },
            null, null, null, 'Facebook / Meta account'
        );
        System.assertEquals(3, [SELECT COUNT() FROM Intake_Config_Change__c WHERE Change_Group__c = :accGroup]);

        RestRequest req = new RestRequest();
        RestResponse res = new RestResponse();
        req.requestURI = '/services/apexrest/whatsapp/webhooks/v1';
        req.httpMethod = 'GET';
        req.params.put('hub.verify_token', 'CUSTOM_VERIFY');
        req.params.put('hub.challenge', '7654321');
        RestContext.request = req;
        RestContext.response = res;

        WhatsAppWebhook.doGet();
        System.assertEquals(200, res.statusCode);
        System.assertEquals('7654321', res.responseBody.toString());
    }

    @IsTest
    static void submissionsPaginationAndIssueSummaries() {
        List<Service__c> rows = new List<Service__c>{
            new Service__c(Name = 'Resume_OK.pdf', Source_Channel__c = WhatsAppWebhook.CHANNEL, Status__c = 'Completed', Detected_Type__c = 'Resume', Status_Message__c = 'Created candidate Asha'),
            new Service__c(Name = 'Resume_Dup.pdf', Source_Channel__c = WhatsAppWebhook.CHANNEL, Status__c = 'Duplicate', Detected_Type__c = 'Resume', Status_Message__c = 'This exact file was already uploaded on 30 Nov 2026.'),
            new Service__c(Name = 'Notes.txt', Source_Channel__c = WhatsAppWebhook.CHANNEL, Status__c = 'Rejected', Detected_Type__c = 'Other', Status_Message__c = '"Notes.txt" is not a supported file type.'),
            new Service__c(Name = 'NoContact.pdf', Source_Channel__c = WhatsAppWebhook.CHANNEL, Status__c = 'Rejected', Detected_Type__c = 'Resume', Status_Message__c = 'Found the name "Ravi" but no email, phone number or LinkedIn profile.'),
            new Service__c(Name = 'Locked.pdf', Source_Channel__c = WhatsAppWebhook.CHANNEL, Status__c = 'Failed', Retry_Count__c = 2, Status_Message__c = 'The AI service could not identify the file: Unhandled provider error.'),
            new Service__c(Name = '919999900001', Source_Channel__c = WhatsAppWebhook.CHANNEL, Status__c = 'New', Status_Message__c = null)
        };
        insert rows;

        WhatsAppConfigController.SubmissionPage page1 = WhatsAppConfigController.getSubmissions(1, 5, 'All');
        System.assertEquals(1, page1.pageNumber);
        System.assertEquals(5, page1.pageSize);
        System.assertEquals(6, page1.totalRecords);
        System.assertEquals(2, page1.totalPages);
        System.assertEquals(5, page1.rows.size());
        System.assertEquals(2, page1.statusCounts.get('Rejected'));
        System.assertEquals(6, page1.statusCounts.get('All'));

        WhatsAppConfigController.SubmissionPage page2 = WhatsAppConfigController.getSubmissions(2, 5, 'All');
        System.assertEquals(2, page2.pageNumber);
        System.assertEquals(1, page2.rows.size());

        WhatsAppConfigController.SubmissionPage rejectedPage = WhatsAppConfigController.getSubmissions(1, 15, 'Rejected');
        System.assertEquals(2, rejectedPage.totalRecords);
        System.assertEquals(2, rejectedPage.rows.size());
        for (Map<String, Object> r : rejectedPage.rows) {
            System.assert(((String) r.get('issueTitle')).startsWith('Issue:'));
            System.assertEquals('error', r.get('issueSeverity'));
        }

        Map<String, String> completedSum = WhatsAppConfigController.summarizeIssue(rows[0]);
        System.assert(completedSum.get('title').contains('No issue'));
        System.assertEquals('ok', completedSum.get('severity'));

        Map<String, String> dupSum = WhatsAppConfigController.summarizeIssue(rows[1]);
        System.assert(dupSum.get('title').startsWith('Duplicate:'));
        System.assertEquals('warn', dupSum.get('severity'));

        Map<String, String> failSum = WhatsAppConfigController.summarizeIssue(rows[4]);
        System.assert(failSum.get('title').contains('Retries: 2'));
        System.assertEquals('error', failSum.get('severity'));

        Map<String, String> newSum = WhatsAppConfigController.summarizeIssue(rows[5]);
        System.assert(newSum.get('title').startsWith('Pending'));
        System.assert(String.isNotBlank(newSum.get('detail')));

        WhatsAppConfigController.permissionOverride = true;
        WhatsAppConfigController.stopSubmission(rows[5].Id);
        Service__c stopped = [SELECT Status__c, Acknowledged__c, Status_Message__c FROM Service__c WHERE Id = :rows[5].Id];
        System.assertEquals('Rejected', stopped.Status__c);
        System.assertEquals(true, stopped.Acknowledged__c);
        System.assert(WhatsAppConfigController.summarizeIssue(stopped).get('title').contains('Stopped manually'));
    }

    @IsTest
    static void metaConsoleInspectDiscoverWebhookAndProfiles() {
        WhatsAppConfigController.permissionOverride = true;
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
            WhatsApp_Enabled__c = true,
            Meta_App_Id__c = '1367258445362752',
            WABA_Id__c = '1363367269107003',
            Phone_Number_Id__c = '1438667399338681',
            Access_Token__c = 'TEST_ACTIVE_TOKEN',
            App_Secret__c = 'TEST_APP_SECRET',
            Verify_Token__c = 'TEST_VERIFY',
            Graph_API_Version__c = 'v21.0'
        );
        Test.setMock(HttpCalloutMock.class, new MetaMockCallout());

        Test.startTest();
        Map<String, Object> tokInfo = WhatsAppConfigController.inspectMetaToken('TEST_TOK', '1367258445362752', 'SEC', 'v20.0');
        Map<String, Object> assets = WhatsAppConfigController.discoverMetaAssets('TEST_TOK', 'v20.0');
        Map<String, Object> subRes = WhatsAppConfigController.checkAndSubscribeWaba('1363367269107003', 'TEST_TOK', 'v20.0', true);
        Map<String, Object> hookRes = WhatsAppConfigController.registerMetaWebhook('1367258445362752', 'SEC', 'https://example.com/hook', null, 'v20.0');
        Test.stopTest();

        System.assertEquals(true, tokInfo.get('ok'));
        System.assertEquals(true, tokInfo.get('isValid'));
        System.assertEquals(true, tokInfo.get('isPermanent'));
        System.assertEquals(true, tokInfo.get('hasMessagingScope'));
        System.assertEquals(true, assets.get('ok'));
        System.assertEquals(1, ((List<Map<String, Object>>) assets.get('wabas')).size());
        System.assertEquals(true, subRes.get('ok'));
        System.assertEquals(true, subRes.get('subscribedSuccess'));
        System.assertEquals(true, hookRes.get('ok'));

        // Profile save + snapshot + normalization + error on missing profile
        String profGroup = WhatsAppConfigController.saveCurrentAsProfile('Sandbox Test', 'Test sandbox WABA');
        System.assertEquals(2, [SELECT COUNT() FROM Intake_Config_Change__c WHERE Change_Group__c = :profGroup]);

        delete [SELECT Id FROM Intake_Config_Change__c WHERE Status__c = 'Applying'];
        String customGroup = WhatsAppConfigController.saveMetaProfile(null, new Map<String, Object>{
            'Account_Name__c' => 'Production Meta',
            'Meta_App_Id__c' => '999999999',
            'WABA_Id__c' => '888888888',
            'Phone_Number_Id__c' => '777777777',
            'Access_Token__c' => 'PROD_TOKEN_1234',
            'App_Secret__c' => 'PROD_SEC_1234',
            'Graph_API_Version__c' => 'v21.0'
        }, false);
        System.assertNotEquals(null, customGroup);

        delete [SELECT Id FROM Intake_Config_Change__c WHERE Status__c = 'Applying'];
        try {
            WhatsAppConfigController.activateMetaProfile('Does_Not_Exist');
            System.assert(false, 'Expected missing profile error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('not found'), e.getMessage());
        }
    }

    @IsTest
    static void facebookOAuthStartCallbackAndCompleteFlow() {
        WhatsAppConfigController.permissionOverride = true;
        Map<String, Object> started = WhatsAppConfigController.startMetaOAuth('1367258445362752', 'APP_SEC_TEST', 'v20.0');
        String nonce = (String) started.get('nonce');
        System.assert(((String) started.get('authUrl')).contains('1367258445362752'));

        // Mismatched state is rejected cleanly
        Test.setCurrentPage(Page.MetaOAuthCallback);
        ApexPages.currentPage().getParameters().put('state', 'WRONG_NONCE');
        ApexPages.currentPage().getParameters().put('code', 'AUTH_CODE_1');
        MetaOAuthCallbackController badCtrl = new MetaOAuthCallbackController();
        badCtrl.completeCallback();
        System.assertEquals(false, badCtrl.success);

        // Missing code branch
        ApexPages.currentPage().getParameters().put('state', nonce);
        ApexPages.currentPage().getParameters().remove('code');
        MetaOAuthCallbackController noCodeCtrl = new MetaOAuthCallbackController();
        noCodeCtrl.completeCallback();
        System.assertEquals(false, noCodeCtrl.success);

        // User cancelled / error_description branch (and completeMetaOAuth cleanup)
        ApexPages.currentPage().getParameters().put('error', 'access_denied');
        ApexPages.currentPage().getParameters().put('error_description', 'User cancelled login');
        MetaOAuthCallbackController denyCtrl = new MetaOAuthCallbackController();
        denyCtrl.completeCallback();
        System.assertEquals(false, denyCtrl.success);
        Map<String, Object> errRes = WhatsAppConfigController.completeMetaOAuth(nonce);
        System.assertEquals(false, errRes.get('ok'));

        // Re-start clean OAuth session
        Map<String, Object> restarted = WhatsAppConfigController.startMetaOAuth('1367258445362752', 'APP_SEC_TEST', 'v20.0');
        String nonce2 = (String) restarted.get('nonce');

        // Pending before completion
        Map<String, Object> pendingRes = WhatsAppConfigController.completeMetaOAuth(nonce2);
        System.assertEquals(true, pendingRes.get('pending'));

        // Valid callback exchanges code via Meta API and stores token cleanly
        Test.setMock(HttpCalloutMock.class, new MetaMockCallout());
        ApexPages.currentPage().getParameters().remove('error');
        ApexPages.currentPage().getParameters().remove('error_description');
        ApexPages.currentPage().getParameters().put('state', nonce2);
        ApexPages.currentPage().getParameters().put('code', 'VALID_CODE_XYZ');
        Test.startTest();
        MetaOAuthCallbackController goodCtrl = new MetaOAuthCallbackController();
        goodCtrl.completeCallback();
        Test.stopTest();

        System.assertEquals(true, goodCtrl.success, goodCtrl.statusMessage);
        Map<String, Object> doneRes = WhatsAppConfigController.completeMetaOAuth(nonce2);
        System.assertEquals(true, doneRes.get('ok'));
        System.assertEquals('LONG_LIVED_META_OAUTH_TOKEN_XYZ123', doneRes.get('accessToken'));
        System.assertEquals('v21.0', doneRes.get('apiVersion'), 'Should capture Graph API version dynamically from Meta header');
        System.assertEquals('Salesforce-WP', doneRes.get('appName'));
        System.assertNotEquals(null, doneRes.get('suggestedVerifyToken'));
        Map<String, Object> assets = (Map<String, Object>) doneRes.get('assets');
        System.assertEquals(1, ((List<Map<String, Object>>) assets.get('wabas')).size());

        delete [SELECT Id FROM Intake_Config_Change__c WHERE Status__c = 'Applying'];
        String discGroup = WhatsAppConfigController.disconnectMetaAccount();
        System.assertEquals(1, [SELECT COUNT() FROM Intake_Config_Change__c WHERE Change_Group__c = :discGroup]);
    }

    @IsTest
    static void siteRestOAuthCallbackFlow() {
        WhatsAppConfigController.permissionOverride = true;
        Map<String, Object> started = WhatsAppConfigController.startMetaOAuth('1367258445362752', 'APP_SEC_TEST', 'v20.0');
        String nonce = (String) started.get('nonce');
        System.assert(String.isNotBlank(WhatsAppConfigController.resolveOAuthRedirectUri()));

        RestRequest req = new RestRequest();
        RestContext.request = req;
        RestContext.response = new RestResponse();
        MetaOAuthCallbackRest.handleCallback();
        System.assertEquals(400, RestContext.response.statusCode);

        req.params.put('state', 'NO_SUCH_NONCE');
        RestContext.response = new RestResponse();
        MetaOAuthCallbackRest.handleCallback();
        System.assertEquals(400, RestContext.response.statusCode);

        Test.setMock(HttpCalloutMock.class, new MetaMockCallout());
        req.params.put('state', nonce);
        req.params.put('code', 'REST_CODE_ABC');
        RestContext.response = new RestResponse();
        Test.startTest();
        MetaOAuthCallbackRest.handleCallback();
        Test.stopTest();
        System.assertEquals(200, RestContext.response.statusCode,
            RestContext.response.responseBody != null ? RestContext.response.responseBody.toString() : 'empty');

        Map<String, Object> restDone = WhatsAppConfigController.completeMetaOAuth(nonce);
        System.assertEquals(true, restDone.get('ok'));
        System.assertEquals('LONG_LIVED_META_OAUTH_TOKEN_XYZ123', restDone.get('accessToken'));
    }

    @IsTest
    static void replyTemplatesCrudSeedActivateAndDelete() {
        WhatsAppConfigController.permissionOverride = true;
        WhatsAppUtils.cachedSetting = null;
        WhatsAppWebhook.clearTemplateCache();

        Map<String, Object> seeded = WhatsAppConfigController.seedDefaultReplyTemplates();
        List<Object> tplList = (List<Object>) seeded.get('templates');
        List<Object> catalog = (List<Object>) seeded.get('catalog');
        System.assert(catalog.size() >= 13, 'Catalog should expose all flow steps');
        System.assertEquals(catalog.size(), tplList.size(), 'Seed should create one starter record per step');

        // Idempotent second seed creates nothing extra
        Map<String, Object> seededAgain = WhatsAppConfigController.seedDefaultReplyTemplates();
        System.assertEquals(catalog.size(), ((List<Object>) seededAgain.get('templates')).size());

        // Create and activate custom RECEIPT_DOC template + custom WELCOME_BODY buttons
        WhatsAppConfigController.saveReplyTemplate(JSON.serialize(new Map<String, Object>{
            'name' => 'Campus Drive Receipt',
            'eventKey' => WhatsAppWebhook.TPL_RECEIPT_DOC,
            'bodyText' => 'Awesome, got {fileName}! Reviewing it for Campus Drive.',
            'isActive' => true
        }));
        WhatsAppConfigController.saveReplyTemplate(JSON.serialize(new Map<String, Object>{
            'name' => 'Campus Welcome Buttons',
            'eventKey' => WhatsAppWebhook.TPL_WELCOME_BODY,
            'bodyText' => 'Hello {senderName}, pick one:',
            'buttonsJson' => JSON.serialize(new List<Map<String, String>>{
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_RESUME, 'title' => 'Send CV' },
                new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_JD, 'title' => 'Send JD' }
            }),
            'isActive' => true
        }));

        Map<String, String> prev = WhatsAppWebhook.previewReplies();
        System.assertEquals('Awesome, got Priya_Resume.pdf! Reviewing it for Campus Drive.', prev.get('receipt'));
        System.assertEquals('Hello Priya, pick one:', prev.get('welcomeBody'));
        System.assert(prev.get('welcomeButtonsJson').contains('Send CV'), prev.get('welcomeButtonsJson'));

        // Creating a second active template on the same step automatically deactivates the sibling
        Map<String, Object> afterSecond = WhatsAppConfigController.saveReplyTemplate(JSON.serialize(new Map<String, Object>{
            'name' => 'Second Receipt Template',
            'eventKey' => WhatsAppWebhook.TPL_RECEIPT_DOC,
            'bodyText' => 'Second active receipt for {fileName}.',
            'isActive' => true
        }));
        Integer activeReceipts = 0;
        Id secondId;
        for (WhatsApp_Reply_Template__c t : [
            SELECT Id, Name, Is_Active__c FROM WhatsApp_Reply_Template__c WHERE Event_Key__c = :WhatsAppWebhook.TPL_RECEIPT_DOC
        ]) {
            if (t.Is_Active__c) activeReceipts++;
            if (t.Name == 'Second Receipt Template') secondId = t.Id;
        }
        System.assertEquals(1, activeReceipts, 'Only one template per Event_Key__c should remain active');
        System.assertNotEquals(null, afterSecond.get('templates'));

        // Toggle off & delete
        WhatsAppConfigController.toggleReplyTemplateActive(secondId, false);
        System.assertEquals(false, [SELECT Is_Active__c FROM WhatsApp_Reply_Template__c WHERE Id = :secondId].Is_Active__c);

        Boolean caughtInvalidBtn = false;
        try {
            WhatsAppConfigController.saveReplyTemplate(JSON.serialize(new Map<String, Object>{
                'name' => 'Too Long Button',
                'eventKey' => WhatsAppWebhook.TPL_WELCOME_BODY,
                'bodyText' => 'Hi',
                'buttonsJson' => JSON.serialize(new List<Map<String, String>>{
                    new Map<String, String>{ 'id' => WhatsAppWebhook.BTN_RESUME, 'title' => 'Way More Than Twenty Chars' }
                })
            }));
        } catch (AuraHandledException e) {
            caughtInvalidBtn = true;
        }
        System.assertEquals(true, caughtInvalidBtn);

        WhatsAppConfigController.deleteReplyTemplate(secondId);
        System.assertEquals(0, [SELECT COUNT() FROM WhatsApp_Reply_Template__c WHERE Id = :secondId]);
    }

    @IsTest
    static void secretOnlySaveAndDisconnectUseProtectedCustomSetting() {
        WhatsAppConfigController.permissionOverride = true;
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
            WhatsApp_Enabled__c = true,
            Account_Label__c = 'Secret Check Profile',
            Phone_Number_Id__c = '1438667399338681'
        );
        WhatsAppUtils.cachedCredentials = new Map<String, WhatsApp_Credential__c>();

        String groupId = WhatsAppConfigController.saveAll(
            new Map<String, Object>{
                'Access_Token__c' => 'EAAT_ONLY_SECRET_SAVE_9999',
                'App_Secret__c' => 'APP_SEC_ONLY_8888',
                'Verify_Token__c' => 'VERIFY_ONLY_7777'
            },
            null, null, null, 'Facebook / Meta account'
        );

        List<Intake_Config_Change__c> logs = [
            SELECT Status__c, Setting_Key__c, New_Value__c
            FROM Intake_Config_Change__c
            WHERE Change_Group__c = :groupId
        ];
        System.assertEquals(3, logs.size());
        for (Intake_Config_Change__c l : logs) {
            System.assertEquals('Applied', l.Status__c, 'Secret-only save should finalize immediately');
        }

        WhatsAppUtils.cachedCredentials = null;
        System.assertEquals('EAAT_ONLY_SECRET_SAVE_9999', WhatsAppUtils.resolveAccessToken());
        System.assertEquals('APP_SEC_ONLY_8888', WhatsAppUtils.resolveAppSecret());
        System.assertEquals('VERIFY_ONLY_7777', WhatsAppUtils.resolveVerifyToken());

        WhatsAppConfigController.Config cfg = WhatsAppConfigController.getConfig();
        System.assertEquals(true, cfg.connectionInfo.get('hasToken'));
        System.assertEquals('****9999', cfg.connectionInfo.get('tokenPreview'));
        System.assertEquals(true, cfg.connectionInfo.get('hasSecret'));
        System.assertEquals('VERIFY_ONLY_7777', cfg.connectionInfo.get('verifyToken'));

        String discGroup = WhatsAppConfigController.disconnectMetaAccount();
        System.assertNotEquals(null, discGroup);
        WhatsAppUtils.cachedCredentials = null;
        System.assertEquals(null, WhatsAppUtils.resolveAccessToken());
        System.assertEquals(null, WhatsAppUtils.resolveAppSecret());
        System.assertEquals(null, WhatsAppUtils.resolveVerifyToken());
    }
}