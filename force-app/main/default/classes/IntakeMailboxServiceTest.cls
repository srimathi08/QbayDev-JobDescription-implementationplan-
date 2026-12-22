/**
 * Inbound mailbox settings (IntakeMailboxService and its use in IntakeConfigController), 02-12-2026.
 * The email service records cannot be inserted in a test, so the current values are given in memory and the API
 * calls are answered by a mock that also records what was sent.
 */
@isTest
private class IntakeMailboxServiceTest {

    private static final String FN_ID = '091000000000001';
    private static final String ADDR_ID = '093000000000001';

    private class ApiMock implements HttpCalloutMock {
        Integer status;
        String body;
        String throwMessage;
        List<HttpRequest> requests = new List<HttpRequest>();
        ApiMock(Integer status, String body) { this.status = status; this.body = body; }
        public HttpResponse respond(HttpRequest req) {
            requests.add(req);
            if (throwMessage != null) throw new CalloutException(throwMessage);
            HttpResponse r = new HttpResponse();
            r.setStatusCode(status);
            if (body != null) r.setBody(body);
            return r;
        }
    }

    private static void givenMailbox(Boolean authRequired, Boolean routingOn, String routingTo) {
        Map<String, Object> fn = new Map<String, Object>{
            'attributes' => new Map<String, Object>{ 'type' => 'EmailServicesFunction' },
            'Id' => FN_ID, 'FunctionName' => 'Service', 'IsActive' => true, 'AuthorizedSenders' => 'quadrobay.com',
            'IsAuthenticationRequired' => authRequired, 'AuthenticationFailureAction' => 'Bounce',
            'AuthorizationFailureAction' => 'Bounce', 'IsErrorRoutingEnabled' => routingOn, 'ErrorRoutingAddress' => routingTo,
            'AttachmentOption' => 'All'
        };
        Map<String, Object> addr = new Map<String, Object>{
            'attributes' => new Map<String, Object>{ 'type' => 'EmailServicesAddress' },
            'Id' => ADDR_ID, 'IsActive' => true, 'AuthorizedSenders' => 'quadrobay.com'
        };
        IntakeMailboxService.functionOverride = (SObject) JSON.deserialize(JSON.serialize(fn), EmailServicesFunction.class);
        IntakeMailboxService.addressesOverride = new List<SObject>{
            (SObject) JSON.deserialize(JSON.serialize(addr), EmailServicesAddress.class)
        };
    }

    private static Map<String, Object> bodyOf(HttpRequest r) {
        return (Map<String, Object>) JSON.deserializeUntyped(r.getBody());
    }

    private static List<Intake_Config_Change__c> history() {
        return [SELECT Setting_Key__c, Old_Value__c, New_Value__c, Status__c, Result_Message__c, Section__c, Change_Group__c
                FROM Intake_Config_Change__c ORDER BY Setting_Key__c];
    }

    // ---------------------------------------------------------------- what the tab shows

    @isTest
    static void listsTheEditableSettingsWithFriendlyOptions() {
        givenMailbox(false, true, 'someone@gmail.com');
        List<IntakeMailboxService.MailboxField> fields = IntakeMailboxService.fields();
        Map<String, IntakeMailboxService.MailboxField> byKey = new Map<String, IntakeMailboxService.MailboxField>();
        for (IntakeMailboxService.MailboxField f : fields) byKey.put(f.apiName, f);
        System.assertEquals(8, fields.size());
        System.assertEquals('quadrobay.com', byKey.get('AuthorizedSenders').value);
        System.assertEquals(true, byKey.get(IntakeMailboxService.ADDRESS_ACTIVE).value);
        System.assert(!byKey.containsKey('AttachmentOption'), 'attachments stay read-only');
        Boolean hasBounce = false;
        for (IntakeMailboxService.Option o : byKey.get('AuthorizationFailureAction').options) {
            if (o.value == 'Bounce') { hasBounce = true; System.assertEquals('Send it back to the sender', o.label); }
        }
        System.assert(hasBounce);
        System.assert(byKey.get('IsActive').warnWhenOff);
        System.assert(byKey.get('IsAuthenticationRequired').warnWhenOn);
    }

    @isTest
    static void configCarriesTheMailboxFields() {
        givenMailbox(false, false, null);
        IntakeConfigController.Config c = IntakeConfigController.getConfig();
        System.assertEquals(8, c.mailboxFields.size());
    }

    // ---------------------------------------------------------------- connection

    @isTest
    static void reportsEachConnectionState() {
        givenMailbox(false, false, null);
        Test.startTest();
        ApiMock ok = new ApiMock(200, '{"Id":"' + FN_ID + '"}');
        Test.setMock(HttpCalloutMock.class, ok);
        IntakeMailboxService.Connection c = IntakeConfigController.checkMailboxConnection();
        System.assertEquals(true, c.connected);
        System.assertEquals('GET', ok.requests[0].getMethod());
        System.assert(ok.requests[0].getEndpoint().startsWith('callout:Intake_Self/services/data/'));

        Test.setMock(HttpCalloutMock.class, new ApiMock(401, '[{"message":"Session expired","errorCode":"INVALID_SESSION_ID"}]'));
        c = IntakeMailboxService.checkConnection();
        System.assertEquals('not_connected', c.state);
        System.assert(!c.connected);

        ApiMock missing = new ApiMock(200, null);
        missing.throwMessage = 'Unable to find NamedCredential with the name Intake_Self';
        Test.setMock(HttpCalloutMock.class, missing);
        System.assertEquals('not_set_up', IntakeMailboxService.checkConnection().state);

        ApiMock noUser = new ApiMock(200, null);
        noUser.throwMessage = 'We could not access the credential. You might not have the required permissions.';
        Test.setMock(HttpCalloutMock.class, noUser);
        System.assertEquals('not_connected', IntakeMailboxService.checkConnection().state);

        Test.setMock(HttpCalloutMock.class, new ApiMock(500, 'oops'));
        System.assertEquals('error', IntakeMailboxService.checkConnection().state);
        Test.stopTest();
    }

    // ---------------------------------------------------------------- saving

    @isTest
    static void savesOnlyChangedValuesAndRecordsThem() {
        givenMailbox(false, true, 'someone@gmail.com');
        IntakeConfigController.permissionOverride = true;
        ApiMock api = new ApiMock(204, null);
        Test.setMock(HttpCalloutMock.class, api);
        Test.startTest();
        String groupId = IntakeConfigController.saveMailbox(
            new Map<String, Object>{
                'AuthorizedSenders' => 'quadrobay.com\n@Client.com',
                'ErrorRoutingAddress' => 'intake-team@quadrobay.com',
                'IsAuthenticationRequired' => false   // unchanged: not sent, not logged
            },
            new Map<String, Object>{ 'AuthorizedSenders' => 'quadrobay.com', 'ErrorRoutingAddress' => 'someone@gmail.com' });
        Test.stopTest();

        System.assertEquals(2, api.requests.size(), 'one call for the email service, one for its address');
        HttpRequest fnCall = api.requests[0];
        System.assert(fnCall.getEndpoint().contains('/sobjects/EmailServicesFunction/' + FN_ID), fnCall.getEndpoint());
        System.assert(fnCall.getEndpoint().endsWith('?_HttpMethod=PATCH'), fnCall.getEndpoint());
        Map<String, Object> fnBody = bodyOf(fnCall);
        System.assertEquals('quadrobay.com,client.com', fnBody.get('AuthorizedSenders'));
        System.assertEquals('intake-team@quadrobay.com', fnBody.get('ErrorRoutingAddress'));
        System.assert(!fnBody.containsKey('IsAuthenticationRequired'));
        Map<String, Object> addrBody = bodyOf(api.requests[1]);
        System.assert(api.requests[1].getEndpoint().contains('/sobjects/EmailServicesAddress/' + ADDR_ID));
        System.assertEquals('quadrobay.com,client.com', addrBody.get('AuthorizedSenders'), 'address list kept equal');

        List<Intake_Config_Change__c> rows = history();
        System.assertEquals(2, rows.size());
        for (Intake_Config_Change__c h : rows) {
            System.assertEquals('Applied', h.Status__c);
            System.assertEquals(groupId, h.Change_Group__c);
            System.assertEquals('Inbound mailbox', h.Section__c);
        }
        System.assertEquals('Mailbox.AuthorizedSenders', rows[0].Setting_Key__c);
        System.assertEquals('quadrobay.com, client.com', rows[0].New_Value__c);
        System.assertEquals('someone@gmail.com', rows[1].Old_Value__c);
    }

    @isTest
    static void switchingTheAddressOffOnlyCallsTheAddress() {
        givenMailbox(false, false, null);
        IntakeConfigController.permissionOverride = true;
        ApiMock api = new ApiMock(204, null);
        Test.setMock(HttpCalloutMock.class, api);
        Test.startTest();
        IntakeConfigController.saveMailbox(new Map<String, Object>{ IntakeMailboxService.ADDRESS_ACTIVE => false }, null);
        Test.stopTest();
        System.assertEquals(1, api.requests.size());
        System.assert(api.requests[0].getEndpoint().contains('EmailServicesAddress'));
        System.assertEquals(false, bodyOf(api.requests[0]).get('IsActive'));
        System.assertEquals('Off', history()[0].New_Value__c);
    }

    @isTest
    static void refusedChangeIsRecordedAsFailedWithTheReason() {
        givenMailbox(false, false, null);
        IntakeConfigController.permissionOverride = true;
        Test.setMock(HttpCalloutMock.class, new ApiMock(400,
            '[{"message":"Insufficient privileges to update this record","errorCode":"INSUFFICIENT_ACCESS"}]'));
        Test.startTest();
        IntakeConfigController.saveMailbox(new Map<String, Object>{ 'IsAuthenticationRequired' => true }, null);
        Test.stopTest();
        Intake_Config_Change__c h = history()[0];
        System.assertEquals('Failed', h.Status__c);
        System.assertEquals('Insufficient privileges to update this record', h.Result_Message__c);
    }

    @isTest
    static void expiredConnectionIsExplained() {
        givenMailbox(false, false, null);
        Test.setMock(HttpCalloutMock.class, new ApiMock(401, '[]'));
        Test.startTest();
        IntakeMailboxService.save(new Map<String, Object>{ 'IsAuthenticationRequired' => true }, null, 'g1');
        Test.stopTest();
        System.assert(history()[0].Result_Message__c.contains('Connect your user again'));
    }

    @isTest
    static void badValuesAreRefusedInPlainWords() {
        givenMailbox(false, false, null);
        IntakeConfigController.permissionOverride = true;
        Test.setMock(HttpCalloutMock.class, new ApiMock(204, null));
        Map<String, String> expected = new Map<String, String>{
            'empty senders' => 'cannot be empty',
            'bad sender' => 'is not a domain',
            'two senders on one line' => '"abc.com xyz.com" is not a domain',
            'bad ending' => '"abc.1" is not a domain',
            'bad email' => 'is not a valid email address',
            'routing without address' => 'needs an email address',
            'bad action' => 'choose one of the options',
            'unknown' => 'cannot be changed here',
            'same value' => 'Nothing was changed'
        };
        Map<String, Map<String, Object>> cases = new Map<String, Map<String, Object>>{
            'empty senders' => new Map<String, Object>{ 'AuthorizedSenders' => '  ' },
            'bad sender' => new Map<String, Object>{ 'AuthorizedSenders' => 'quadrobay' },
            'two senders on one line' => new Map<String, Object>{ 'AuthorizedSenders' => 'abc.com xyz.com' },
            'bad ending' => new Map<String, Object>{ 'AuthorizedSenders' => 'abc.1' },
            'bad email' => new Map<String, Object>{ 'ErrorRoutingAddress' => 'abc@' },
            'routing without address' => new Map<String, Object>{ 'IsErrorRoutingEnabled' => true },
            'bad action' => new Map<String, Object>{ 'AuthorizationFailureAction' => 'Explode' },
            'unknown' => new Map<String, Object>{ 'AttachmentOption' => 'None' },
            'same value' => new Map<String, Object>{ 'AuthorizedSenders' => 'QuadroBay.com' }
        };
        for (String name : cases.keySet()) {
            try {
                IntakeConfigController.saveMailbox(cases.get(name), null);
                System.assert(false, name + ' should be refused');
            } catch (AuraHandledException e) {
                System.assert(e.getMessage().contains(expected.get(name)), name + ': ' + e.getMessage());
            }
        }
        System.assertEquals(0, history().size(), 'nothing recorded for refused input');
    }

    @isTest
    static void changeBySomeoneElseIsRefused() {
        givenMailbox(true, false, null);
        IntakeConfigController.permissionOverride = true;
        try {
            IntakeConfigController.saveMailbox(new Map<String, Object>{ 'IsAuthenticationRequired' => false },
                new Map<String, Object>{ 'IsAuthenticationRequired' => false });
            System.assert(false, 'should be refused');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('changed by someone else'), e.getMessage());
        }
    }

    @isTest
    static void viewersCannotSave() {
        givenMailbox(false, false, null);
        IntakeConfigController.permissionOverride = false;
        try {
            IntakeConfigController.saveMailbox(new Map<String, Object>{ 'IsAuthenticationRequired' => true }, null);
            System.assert(false, 'should be refused');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Manage Intake Configuration'), e.getMessage());
        }
    }

    // ---------------------------------------------------------------- restore

    @isTest
    static void restorePutsBackTheOldMailboxValue() {
        givenMailbox(true, false, null);
        IntakeConfigController.permissionOverride = true;
        Intake_Config_Change__c h = new Intake_Config_Change__c(Change_Group__c = 'old', Section__c = 'Inbound mailbox',
            Setting__c = 'Check that the sender is genuine (SPF/DKIM)', Setting_Key__c = 'Mailbox.IsAuthenticationRequired',
            Old_Value__c = 'Off', New_Value__c = 'On', Status__c = 'Applied');
        insert h;
        ApiMock api = new ApiMock(204, null);
        Test.setMock(HttpCalloutMock.class, api);
        Test.startTest();
        IntakeConfigController.restoreChange(h.Id);
        Test.stopTest();
        System.assertEquals(false, bodyOf(api.requests[0]).get('IsAuthenticationRequired'));
    }

    @isTest
    static void shownValuesTurnBackIntoSavedValues() {
        givenMailbox(false, false, null);
        System.assertEquals(true, IntakeMailboxService.fromDisplay('IsActive', 'On'));
        System.assertEquals(false, IntakeMailboxService.fromDisplay('IsActive', 'Off'));
        System.assertEquals('Bounce', IntakeMailboxService.fromDisplay('AuthorizationFailureAction', 'Send it back to the sender'));
        System.assertEquals('a.com,b.com', IntakeMailboxService.fromDisplay('AuthorizedSenders', 'a.com, b.com'));
        System.assertEquals('', IntakeMailboxService.fromDisplay('ErrorRoutingAddress', '(blank)'));
        try {
            IntakeMailboxService.fromDisplay('AttachmentOption', 'All');
            System.assert(false);
        } catch (IntakeMailboxService.MailboxException e) {
            System.assert(e.getMessage().contains('cannot be restored'));
        }
    }

    @isTest
    static void missingEmailServiceIsReported() {
        IntakeMailboxService.functionOverride = null;
        IntakeMailboxService.addressesOverride = new List<SObject>();
        Test.setMock(HttpCalloutMock.class, new ApiMock(200, '{}'));
        // works with the real email service, and gives a clear message instead of failing when it is missing
        IntakeMailboxService.Connection c = IntakeMailboxService.checkConnection();
        System.assertNotEquals(null, c.state);
        System.assertNotEquals(null, c.message);
    }
}