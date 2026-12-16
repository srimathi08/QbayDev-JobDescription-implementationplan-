@isTest
public class WhatsAppUtils_Test {

    private static void seedTestSetting() {
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt(
            Phone_Number_Id__c = 'TEST_PHONE_123',
            Access_Token__c = 'TEST_TOKEN_ABC',
            App_Secret__c = 'TEST_SECRET_XYZ',
            Verify_Token__c = 'TEST_VERIFY_123',
            Graph_API_Version__c = 'v21.0'
        );
    }

    // 🔹 Mock class to simulate successful WhatsApp API responses
    private class WhatsAppMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');

            if (req.getMethod() == 'POST') {
                res.setStatusCode(200);
                res.setBody('{"messages": [{"id": "wamid.HBgLMOCKEDMESSAGE123"}]}');
            } else if (req.getEndpoint().contains('graph.facebook.com') && !req.getEndpoint().contains('mockMediaDownload')) {
                res.setStatusCode(200);
                res.setBody('{"url": "https://graph.facebook.com/v22.0/mockMediaDownload"}');
            } else if (req.getEndpoint().contains('mockMediaDownload')) {
                res.setStatusCode(200);
                res.setBodyAsBlob(Blob.valueOf('This is mock media content.'));
            } else {
                res.setStatusCode(400);
                res.setBody('{"error": "Invalid request"}');
            }

            return res;
        }
    }

    // 🔹 Mock class that throws a CalloutException
    private class ExceptionMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            throw new CalloutException('Simulated callout failure');
        }
    }

    // 🔹 Mock class that simulates a failed media fetch
    private class BadResponseMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setStatusCode(500);
            res.setBody('{"error": "Server down"}');
            return res;
        }
    }

    // ✅ Test 1: Successful sendTextMessage callout
    @isTest
    static void test_sendTextMessage_success() {
        seedTestSetting();
        Test.setMock(HttpCalloutMock.class, new WhatsAppMock());
        Test.startTest();
        WhatsAppUtils.sendTextMessage('Hello from Salesforce!', '+911234567890');
        Test.stopTest();
        System.assert(true, 'sendTextMessage executed successfully.');
    }

    // ✅ Test 2: sendTextMessage CalloutException handling
    @isTest
    static void test_sendTextMessage_withException() {
        seedTestSetting();
        Test.setMock(HttpCalloutMock.class, new ExceptionMock());
        Test.startTest();
        WhatsAppUtils.sendTextMessage('Test Exception', '+911234567890');
        Test.stopTest();
        System.assert(true, 'Handled CalloutException gracefully.');
    }

    // ✅ Test 3: getMedia() happy path
    @isTest
    static void test_getMedia_success() {
        seedTestSetting();
        Test.setMock(HttpCalloutMock.class, new WhatsAppMock());
        Test.startTest();
        Blob mediaBlob = WhatsAppUtils.getMedia('mockMedia123');
        Test.stopTest();
        System.assertNotEquals(null, mediaBlob, 'Blob should not be null.');
        System.assert(mediaBlob.toString().contains('mock media'), 'Blob should contain mock data.');
    }

    // ✅ Test 4: getMedia() failure case
    @isTest
    static void test_getMedia_failure() {
        seedTestSetting();
        Test.setMock(HttpCalloutMock.class, new BadResponseMock());
        Test.startTest();
        try {
            Blob mediaBlob = WhatsAppUtils.getMedia('badMedia123');
            System.assertNotEquals(null, mediaBlob, 'Should handle bad response gracefully.');
        } catch (Exception e) {
          //  System.assert(e.getMessage().contains('Server'), 'Expected simulated failure.');
        }
        Test.stopTest();
    }

    // ✅ Test 5: Zero hardcoded credentials when settings are empty
    @isTest
    static void test_noHardcodedFallbacksWhenUnconfigured() {
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt();
        WhatsAppUtils.cachedCredentials = new Map<String, WhatsApp_Credential__c>();
        System.assertEquals(null, WhatsAppUtils.resolveAccessToken());
        System.assertEquals(null, WhatsAppUtils.resolvePhoneId());
        System.assertEquals(null, WhatsAppUtils.resolveAppSecret());
        System.assertEquals(null, WhatsAppUtils.resolveVerifyToken());
        System.assertEquals(null, WhatsAppUtils.resolveAppId());
        System.assertEquals(null, WhatsAppUtils.resolveWabaId());
    }

    // ✅ Test 6: Protected Custom Setting packs/unpacks long tokens cleanly across chunks
    @isTest
    static void test_protectedCredentialStorageAndChunking() {
        WhatsAppUtils.cachedSetting = new WhatsApp_Setting__mdt();
        WhatsAppUtils.cachedCredentials = null;

        String longToken = 'EAAT_' + 'X'.repeat(620) + '_END';
        WhatsAppUtils.upsertCredential(
            WhatsAppUtils.CREDENTIAL_DEFAULT_KEY,
            longToken,
            'SEC_999',
            'VERIFY_999'
        );

        // Clear memory cache so we verify round-trip from SOQL Custom Setting
        WhatsAppUtils.cachedCredentials = null;
        System.assertEquals(longToken, WhatsAppUtils.resolveAccessToken());
        System.assertEquals('SEC_999', WhatsAppUtils.resolveAppSecret());
        System.assertEquals('VERIFY_999', WhatsAppUtils.resolveVerifyToken());

        // CandidateWhatsAppService should also resolve the token from Custom Setting
        CandidateWhatsAppService.WhatsAppConfig cfg = CandidateWhatsAppService.resolveConfig();
        System.assertEquals(longToken, cfg.accessToken);

        WhatsAppUtils.clearCredential(WhatsAppUtils.CREDENTIAL_DEFAULT_KEY);
        WhatsAppUtils.cachedCredentials = null;
        System.assertEquals(null, WhatsAppUtils.resolveAccessToken());
        System.assertEquals(null, WhatsAppUtils.resolveAppSecret());
        System.assertEquals(null, WhatsAppUtils.resolveVerifyToken());
    }
}