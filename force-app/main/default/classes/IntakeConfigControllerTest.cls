/**
 * Tests for the Intake Configuration tab: IntakeConfigController, IntakeConfigDeployCallback, IntakeText and the
 * new Intake Setting values in IntakeRouter / parseEmail.
 */
@isTest
private class IntakeConfigControllerTest {

    private static Object currentSetting(String api) {
        Intake_Setting__mdt s = Intake_Setting__mdt.getInstance('Default');
        return s == null ? null : s.get(api);
    }

    // ---------------------------------------------------------------- reading

    @isTest
    static void getConfigReturnsEverySection() {
        IntakeConfigController.permissionOverride = true;
        Test.startTest();
        IntakeConfigController.Config c = IntakeConfigController.getConfig();
        Test.stopTest();
        System.assertEquals(true, c.canEdit);
        Set<String> sections = new Set<String>();
        for (IntakeConfigController.Field f : c.fields) sections.add(f.section);
        for (String s : new List<String>{ 'general', 'senders', 'files', 'retry', 'ack', 'alerts', 'wording', 'branding' }) {
            System.assert(sections.contains(s), 'missing section ' + s);
        }
        System.assertEquals(63, c.messages.size(), 'all wording records are listed');
        for (Integer i = 1; i < c.messages.size(); i++) {
            System.assert(c.messages[i - 1].sortOrder <= c.messages[i].sortOrder, 'messages are sorted');
        }
        System.assert(!c.checks.isEmpty());
        System.assertNotEquals(null, c.retryJob.get('wantedCron'));
    }

    @isTest
    static void previewBuildsASampleEmail() {
        Map<String, String> p = IntakeConfigController.getPreview();
        System.assert(p.get('subject').startsWith('RE: '));
        System.assert(p.get('text').contains('Priya Sharma'));
        System.assert(p.get('html').contains('Acme Corp'));
    }

    @isTest
    static void viewersCannotSave() {
        IntakeConfigController.permissionOverride = false;
        try {
            IntakeConfigController.saveFields('setting', new Map<String, Object>{ 'Max_Retries__c' => 3 }, null, 'retry');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Manage Intake Configuration'));
        }
        System.assertEquals(false, IntakeConfigController.getConfig().canEdit);
    }

    // ---------------------------------------------------------------- saving settings

    @isTest
    static void savingASettingLogsTheChange() {
        IntakeConfigController.permissionOverride = true;
        Decimal before = (Decimal) currentSetting('Max_Retries__c');
        Integer newValue = before == 4 ? 3 : 4;
        String groupId = IntakeConfigController.saveFields('setting',
            new Map<String, Object>{ 'Max_Retries__c' => newValue }, new Map<String, Object>{ 'Max_Retries__c' => before }, 'retry');
        List<Intake_Config_Change__c> log = [SELECT Setting_Key__c, New_Value__c, Status__c FROM Intake_Config_Change__c WHERE Change_Group__c = :groupId];
        System.assertEquals(1, log.size());
        System.assertEquals('Intake_Setting.Default.Max_Retries__c', log[0].Setting_Key__c);
        System.assertEquals(String.valueOf(newValue), log[0].New_Value__c);
        System.assertEquals('Applying', log[0].Status__c);

        // a second save while the first is applying is refused
        try {
            IntakeConfigController.saveFields('setting', new Map<String, Object>{ 'Max_Retries__c' => 1 }, null, 'retry');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('still being applied'));
        }
    }

    @isTest
    static void someoneElsesChangeIsNotOverwritten() {
        IntakeConfigController.permissionOverride = true;
        try {
            IntakeConfigController.saveFields('setting', new Map<String, Object>{ 'Max_Retries__c' => 1 },
                new Map<String, Object>{ 'Max_Retries__c' => 99 }, 'retry');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('changed by someone else'));
        }
    }

    @isTest
    static void invalidValuesAreRefusedInPlainWords() {
        IntakeConfigController.permissionOverride = true;
        Map<String, Object> bad = new Map<String, Object>{
            'Max_Retries__c' => 9,
            'Failure_Alert_Emails__c' => 'not-an-email',
            'Acknowledgement_Domains__c' => 'quadro bay',
            'Allowed_Extensions__c' => 'exe'
        };
        try {
            IntakeConfigController.saveFields('setting', bad, null, 'retry');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            String m = e.getMessage();
            System.assert(m.contains('at most 5'), m);
            System.assert(m.contains('not a valid email address'), m);
            System.assert(m.contains('is not allowed'), m);
        }
    }

    @isTest
    static void validationRules() {
        IntakeConfigController.Field n = new IntakeConfigController.Field();
        n.kind = 'number'; n.label = 'N'; n.min = 1; n.max = 10;
        System.assertEquals(null, IntakeConfigController.validate(n, ''));
        System.assertEquals(null, IntakeConfigController.validate(n, 5));
        System.assertNotEquals(null, IntakeConfigController.validate(n, '2.5'));
        System.assertNotEquals(null, IntakeConfigController.validate(n, 'abc'));
        System.assertNotEquals(null, IntakeConfigController.validate(n, 0));
        IntakeConfigController.Field c = new IntakeConfigController.Field();
        c.kind = 'colour'; c.label = 'C';
        System.assertEquals(null, IntakeConfigController.validate(c, '#EA6630'));
        System.assertNotEquals(null, IntakeConfigController.validate(c, 'orange'));
        IntakeConfigController.Field u = new IntakeConfigController.Field();
        u.kind = 'url'; u.label = 'U';
        System.assertNotEquals(null, IntakeConfigController.validate(u, 'http://x.com/a.png'));
        IntakeConfigController.Field d = new IntakeConfigController.Field();
        d.kind = 'domains'; d.label = 'D';
        System.assertEquals(null, IntakeConfigController.validate(d, 'quadrobay.com, @example.co.in'));
        // NEW-38 (22-12-2026): one entry per line, a space does not separate entries, the ending has 2+ letters
        System.assertEquals(null, IntakeConfigController.validate(d, 'quadrobay.com\r\n example.co.in \nmy-client.io'));
        System.assert(IntakeConfigController.validate(d, 'abc.com xyz.com').contains('"abc.com xyz.com" is not a valid domain'));
        System.assert(IntakeConfigController.validate(d, 'quadro bay.com').contains('"quadro bay.com"'));
        for (String bad : new List<String>{ '1.2', 'abc.c', 'quadrobay', '-abc.com', 'abc..com', 'a@abc.com' }) {
            System.assertNotEquals(null, IntakeConfigController.validate(d, bad), bad);
        }
        IntakeConfigController.Field m = new IntakeConfigController.Field();
        m.kind = 'emails'; m.label = 'M';
        System.assertEquals(null, IntakeConfigController.validate(m, 'a@quadrobay.com\nb@quadrobay.com'));
        System.assertNotEquals(null, IntakeConfigController.validate(m, 'a@quadrobay.com b@quadrobay.com'));
        IntakeConfigController.Field a = new IntakeConfigController.Field();
        a.kind = 'address'; a.label = 'A';
        System.assertNotEquals(null, IntakeConfigController.validate(a, 'nobody-here@example.invalid'));
        IntakeConfigController.Field t = new IntakeConfigController.Field();
        t.kind = 'text'; t.label = 'T'; t.max = 5;
        System.assertNotEquals(null, IntakeConfigController.validate(t, 'too long text'));

        System.assertEquals('On', IntakeConfigController.display(true));
        System.assertEquals('(blank)', IntakeConfigController.display(null));
        System.assertEquals('3', IntakeConfigController.display(3.0));
        System.assert(IntakeConfigController.sameValue(3, '3.0'));
        System.assert(IntakeConfigController.sameValue(null, ''));
        System.assert(IntakeConfigController.sameValue(true, 'true'));
        System.assert(!IntakeConfigController.sameValue('a', 'b'));
    }

    @isTest
    static void brandingCanBeSaved() {
        IntakeConfigController.permissionOverride = true;
        String groupId = IntakeConfigController.saveFields('branding',
            new Map<String, Object>{ 'Help_Text__c' => 'Questions? Write to the recruitment team.' }, null, 'branding');
        System.assertEquals(1, [SELECT COUNT() FROM Intake_Config_Change__c WHERE Change_Group__c = :groupId]);
    }

    // ---------------------------------------------------------------- wording

    @isTest
    static void wordingIsSavedAndChecked() {
        IntakeConfigController.permissionOverride = true;
        String groupId = IntakeConfigController.saveMessages(new Map<String, String>{ 'ACK_THANKS' => 'Many thanks,' }, null);
        System.assertEquals(1, [SELECT COUNT() FROM Intake_Config_Change__c WHERE Change_Group__c = :groupId]);
    }

    @isTest
    static void wordingRulesProtectTheSystem() {
        IntakeConfigController.permissionOverride = true;
        try {
            IntakeConfigController.saveMessages(new Map<String, String>{
                'ACK_REFERENCE' => 'Ref {0}',          // must keep "Reference: {0}"
                'ACK_THANKS' => 'Thanks {3}'           // placeholder not available
            }, null);
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('must keep'), e.getMessage());
            System.assert(e.getMessage().contains('{3}'), e.getMessage());
        }
        try {
            // same as the built-in text: nothing to save
            IntakeConfigController.saveMessages(new Map<String, String>{ 'ACK_THANKS' => 'Thanks,' }, null);
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Nothing was changed'));
        }
    }

    @isTest
    static void customWordingIsUsedOnlyWhenSwitchedOn() {
        IntakeRouter.Settings cfg = IntakeRouter.getSettings();
        IntakeText.customTexts = new Map<String, String>{
            'ACK_CANDIDATE_CREATED' => 'candidate added to Salesforce',
            'ACK_GREETING' => 'Dear {0},',
            'ACK_REFERENCE' => 'Ref {0}'   // invalid: the built-in reference text must be kept
        };
        cfg.useCustomWording = false;
        Map<String, String> off = parseEmail.previewAcknowledgement();
        System.assert(off.get('text').contains('new candidate created'), 'built-in text while off');
        System.assertEquals('x', IntakeText.get('ACK_CANDIDATE_CREATED', 'x'));

        cfg.useCustomWording = true;
        Map<String, String> onText = parseEmail.previewAcknowledgement();
        System.assert(onText.get('text').contains('candidate added to Salesforce'), onText.get('text'));
        System.assert(onText.get('text').contains('Dear '), 'custom greeting');
        System.assert(onText.get('text').contains('Reference: EM-'), 'reference text is protected');
        System.assertEquals('fallback', IntakeText.get('NOT_A_KEY', 'fallback'));
    }

    @isTest
    static void textHelpers() {
        System.assertEquals('for Acme', IntakeText.fill('NONE', 'for {0}', new List<Object>{ 'Acme' }));
        System.assertEquals('a b', IntakeText.replace('a {0}', new List<Object>{ 'b' }));
        System.assertEquals('a ', IntakeText.replace('a {0}', new List<Object>{ null }));
        // label texts keep String.format behaviour while custom wording is off
        IntakeRouter.getSettings().useCustomWording = false;
        System.assertEquals(String.format('Hi {0},', new List<Object>{ 'Asha' }),
            IntakeText.formatLabel('ACK_GREETING', 'Hi {0},', new List<Object>{ 'Asha' }));
        IntakeRouter.getSettings().useCustomWording = true;
        IntakeText.customTexts = new Map<String, String>{ 'ACK_GREETING' => 'Hi {0}, it\'s done' };
        System.assertEquals('Hi Asha, it\'s done', IntakeText.formatLabel('ACK_GREETING', 'Hi {0},', new List<Object>{ 'Asha' }));
    }

    @isTest
    static void wordingRecordsAreReadWhenSwitchedOn() {
        IntakeRouter.getSettings().useCustomWording = true;
        IntakeText.customTexts = null; // load from the Intake Message records
        // all records ship with a blank Message Text, so the built-in text is used
        System.assertEquals('Thanks,', IntakeText.get('ACK_THANKS', 'Thanks,'));
        System.assertEquals('for Acme', IntakeText.fill('ACK_JD_FOR_CLIENT', 'for {0}', new List<Object>{ 'Acme' }));
        System.assertEquals('Hi Asha,', IntakeText.formatLabel('ACK_GREETING', 'Hi {0},', new List<Object>{ 'Asha' }));
        System.assertNotEquals(null, IntakeText.customTexts, 'records were loaded once');
    }

    @isTest
    static void failureAlertUsesWording() {
        IntakeRouter.Settings cfg = IntakeRouter.getSettings();
        cfg.useCustomWording = true;
        IntakeText.customTexts = new Map<String, String>{ 'ALERT_SUBJECT' => 'Intake problem: {0} file(s)' };
        System.assertEquals('Intake problem: 2 file(s)',
            IntakeText.fill('ALERT_SUBJECT', 'Email intake: {0} file(s) could not be processed', new List<Object>{ 2 }));
    }

    // ---------------------------------------------------------------- restore, job, test email

    @isTest
    static void restorePutsBackTheOldValue() {
        IntakeConfigController.permissionOverride = true;
        Decimal before = (Decimal) currentSetting('Max_Retries__c');
        String old = before == 4 ? '3' : '4';
        Intake_Config_Change__c h = new Intake_Config_Change__c(Section__c = 'retry', Setting__c = 'Number of automatic retries',
            Setting_Key__c = 'Intake_Setting.Default.Max_Retries__c', Old_Value__c = old, New_Value__c = String.valueOf(before),
            Status__c = 'Applied');
        insert h;
        String groupId = IntakeConfigController.restoreChange(h.Id);
        Intake_Config_Change__c r = [SELECT New_Value__c FROM Intake_Config_Change__c WHERE Change_Group__c = :groupId];
        System.assertEquals(old, r.New_Value__c);

        Intake_Config_Change__c w = new Intake_Config_Change__c(Section__c = 'Email wording', Setting__c = 'Thanks',
            Setting_Key__c = 'Intake_Message.ACK_THANKS.Message_Text__c', Old_Value__c = 'Cheers,', Status__c = 'Applied');
        insert w;
        // the first restore is still applying
        try {
            IntakeConfigController.restoreChange(w.Id);
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('still being applied'));
        }
    }

    @isTest
    static void restoreOfWording() {
        IntakeConfigController.permissionOverride = true;
        Intake_Config_Change__c w = new Intake_Config_Change__c(Section__c = 'Email wording', Setting__c = 'Thanks',
            Setting_Key__c = 'Intake_Message.ACK_THANKS.Message_Text__c', Old_Value__c = 'Cheers,', Status__c = 'Applied');
        insert w;
        String groupId = IntakeConfigController.restoreChange(w.Id);
        System.assertEquals('Cheers,', [SELECT New_Value__c FROM Intake_Config_Change__c WHERE Change_Group__c = :groupId].New_Value__c);
    }

    @isTest
    static void retryJobCanBeStoppedStartedAndRescheduled() {
        IntakeConfigController.permissionOverride = true;
        Test.startTest();
        IntakeConfigController.retryJob('reschedule');
        System.assertEquals(1, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :IntakeRouter.JOB_NAME]);
        IntakeConfigController.retryJob('stop');
        System.assertEquals(0, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :IntakeRouter.JOB_NAME]);
        IntakeConfigController.retryJob('start');
        System.assertEquals(1, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = :IntakeRouter.JOB_NAME]);
        try {
            IntakeConfigController.retryJob('start');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('already scheduled'));
        }
        Test.stopTest();
        System.assertEquals(3, [SELECT COUNT() FROM Intake_Config_Change__c WHERE Status__c = 'Applied']);
    }

    @isTest
    static void testEmailGoesToTheCurrentUser() {
        System.assertEquals(UserInfo.getUserEmail(), IntakeConfigController.sendTestToMe());
    }

    // ---------------------------------------------------------------- deploy callback

    @isTest
    static void callbackMarksChangesAppliedOrFailed() {
        insert new List<Intake_Config_Change__c>{
            new Intake_Config_Change__c(Setting_Key__c = 'k1', Deploy_Job_Id__c = '0Afxx0000000001AAA', Status__c = 'Applying'),
            new Intake_Config_Change__c(Setting_Key__c = 'k2', Deploy_Job_Id__c = '0Afxx0000000002AAA', Status__c = 'Applying')
        };
        Metadata.DeployResult ok = new Metadata.DeployResult();
        ok.id = '0Afxx0000000001AAA';
        ok.status = Metadata.DeployStatus.Succeeded;
        new IntakeConfigDeployCallback().handleResult(ok, null);

        Metadata.DeployResult bad = new Metadata.DeployResult();
        bad.id = '0Afxx0000000002AAA';
        bad.status = Metadata.DeployStatus.Failed;
        bad.errorMessage = 'Field is not writeable';
        bad.details = new Metadata.DeployDetails();
        Metadata.DeployMessage dm = new Metadata.DeployMessage();
        dm.fullName = 'Intake_Setting.Default';
        dm.problem = 'bad value';
        bad.details.componentFailures = new List<Metadata.DeployMessage>{ dm };
        new IntakeConfigDeployCallback().handleResult(bad, null);

        Map<String, Intake_Config_Change__c> byKey = new Map<String, Intake_Config_Change__c>();
        for (Intake_Config_Change__c c : [SELECT Setting_Key__c, Status__c, Result_Message__c FROM Intake_Config_Change__c]) byKey.put(c.Setting_Key__c, c);
        System.assertEquals('Applied', byKey.get('k1').Status__c);
        System.assertEquals('Failed', byKey.get('k2').Status__c);
        System.assert(byKey.get('k2').Result_Message__c.contains('bad value'));
        new IntakeConfigDeployCallback().handleResult(null, null); // never throws
    }

    @isTest
    static void historyIsCompleteWhicheverJobRunsFirst() {
        Metadata.DeployResult ok = new Metadata.DeployResult();
        ok.id = '0Afxx0000000003AAA';
        ok.status = Metadata.DeployStatus.Succeeded;

        // 1. log job first, then the callback: the rows are updated to Applied
        List<Intake_Config_Change__c> a = new List<Intake_Config_Change__c>{
            new Intake_Config_Change__c(Change_Group__c = 'GROUPA', Setting_Key__c = 'a1', Status__c = 'Applying', Deploy_Job_Id__c = ok.id)
        };
        new IntakeConfigDeployCallback.LogWriter('GROUPA', a).execute(null);
        new IntakeConfigDeployCallback('GROUPA', a).handleResult(ok, null);
        System.assertEquals('Applied', [SELECT Status__c FROM Intake_Config_Change__c WHERE Change_Group__c = 'GROUPA'].Status__c);

        // 2. callback first: it writes the final rows itself, the log job then skips
        Metadata.DeployResult bad = new Metadata.DeployResult();
        bad.id = '0Afxx0000000004AAA';
        bad.status = Metadata.DeployStatus.Failed;
        bad.errorMessage = 'Not allowed';
        List<Intake_Config_Change__c> b = new List<Intake_Config_Change__c>{
            new Intake_Config_Change__c(Change_Group__c = 'GROUPB', Setting_Key__c = 'b1', Status__c = 'Applying')
        };
        new IntakeConfigDeployCallback('GROUPB', b).handleResult(bad, null);
        new IntakeConfigDeployCallback.LogWriter('GROUPB', b).execute(null);
        List<Intake_Config_Change__c> rows = [SELECT Status__c, Result_Message__c, Deploy_Job_Id__c FROM Intake_Config_Change__c WHERE Change_Group__c = 'GROUPB'];
        System.assertEquals(1, rows.size(), 'written once');
        System.assertEquals('Failed', rows[0].Status__c);
        System.assertEquals('Not allowed', rows[0].Result_Message__c);
        System.assertEquals(bad.id, rows[0].Deploy_Job_Id__c);
    }

    // ---------------------------------------------------------------- new settings in the pipeline

    @isTest
    static void newSettingsKeepTheOldBehaviourByDefault() {
        IntakeRouter.Settings s = new IntakeRouter.Settings();
        System.assertEquals(3, s.retryLookbackDays);
        System.assertEquals(60, s.stuckMinutes);
        System.assertEquals(40, s.retryBatchSize);
        System.assertEquals(17, s.retryRunMinute);
        System.assertEquals(150, s.scannedImageMinKb);
        System.assertEquals(6, s.forwardedEmailMaxMb);
        System.assertEquals(false, s.useCustomWording);
        System.assertEquals('0 17 * * * ?', IntakeRouter.hourlyCron(null));
        System.assertEquals('0 17 * * * ?', IntakeRouter.hourlyCron(75));
        System.assertEquals('0 5 * * * ?', IntakeRouter.hourlyCron(5));
    }

    @isTest
    static void retryJobUsesTheSettings() {
        IntakeRouter.Settings cfg = IntakeRouter.getSettings();
        cfg.enabled = true;
        cfg.retryChannels = new Set<String>{ 'Email' };
        cfg.retryBatchSize = 1;
        cfg.maxRetries = 2;
        insert new List<Service__c>{
            new Service__c(Name = 'a.pdf', Source_Channel__c = 'Email', Status__c = 'Failed', Retry_Count__c = 0),
            new Service__c(Name = 'b.pdf', Source_Channel__c = 'Email', Status__c = 'Failed', Retry_Count__c = 0)
        };
        Test.startTest();
        Integer restarted = IntakeRouter.runRetry();
        Test.stopTest();
        System.assertEquals(1, restarted, 'batch size from the settings');
    }
}