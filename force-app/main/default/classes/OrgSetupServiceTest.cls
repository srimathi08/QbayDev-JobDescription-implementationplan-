@IsTest
private class OrgSetupServiceTest {

    static DataAskService.Answer ask(String q) {
        OrgSetupService.Topic t = OrgSetupService.detect(q);
        Assert.isNotNull(t, 'not read as a setup question: ' + q);
        return OrgSetupService.answer(t);
    }

    static void expectKey(String q, String key) {
        OrgSetupService.Topic t = OrgSetupService.detect(q);
        Assert.areEqual(key, t == null ? null : t.key, q);
    }

    @IsTest
    static void readsTheKindOfSetupQuestion() {
        expectKey('what are the record types we are used for the accounts', 'RECORD_TYPES');
        expectKey('what are the stages of opportunity', 'PICKLIST');
        expectKey('picklist values of Lead Status', 'PICKLIST');
        expectKey('what fields are on Opportunity', 'FIELDS');
        expectKey('required fields of account', 'FIELDS');
        expectKey('list all custom objects', 'OBJECTS');
        expectKey('list views of leads', 'LIST_VIEWS');
        expectKey('show all reports', 'REPORTS');
        expectKey('which dashboards do we have', 'DASHBOARDS');
        expectKey('email templates', 'EMAIL_TEMPLATES');
        expectKey('how many active users are there', 'USERS');
        expectKey('what profiles are in the org', 'PROFILES');
        expectKey('show the role hierarchy', 'ROLES');
        expectKey('list permission sets', 'PERMISSION_SETS');
        expectKey('which queues are there', 'QUEUES');
        expectKey('public groups', 'GROUPS');
        expectKey('show active flows', 'FLOWS');
        expectKey('list apex classes', 'APEX_CLASSES');
        expectKey('what apex triggers do we have', 'APEX_TRIGGERS');
        expectKey('how many licenses are used', 'LICENSES');
        expectKey('org details', 'ORG');
        expectKey('what is our data storage usage', 'ORG');
        expectKey('validation rules on opportunity', 'UNSUPPORTED');
        // people and record questions are not setup questions
        for (String q : new List<String>{
            'Salesforce developer Chennai 5+ years', 'show candidate profiles with java', 'open roles in Chennai',
            'developers with apex classes experience', 'opportunities created last week', 'candidates without LinkedIn',
            'show me the Direct Customers record types records'
        }) {
            Assert.isNull(OrgSetupService.detect(q), q);
        }
    }

    @IsTest
    static void everyoneTopicsAnswerFromSetup() {
        OrgSetupService.adminOverride = false;
        DataAskService.Answer a = ask('what are the stages of opportunity');
        Assert.areEqual('setup', a.source);
        Assert.isFalse(a.usedAi);
        Assert.isTrue(a.title.startsWith('Stage'), a.title);
        Assert.isTrue(a.totalCount > 0);
        Assert.areEqual(a.rows.size(), a.totalCount);

        a = ask('picklist values of opportunity');
        Assert.isTrue(a.totalCount > 0, a.title);

        a = ask('what fields are on Opportunity');
        Assert.areEqual('Fields of Opportunity', a.title);
        Set<String> apis = new Set<String>();
        for (Map<String, Object> r : a.rows) apis.add((String) r.get('ApiName'));
        Assert.isTrue(apis.contains('StageName'));

        a = ask('required fields of opportunity');
        for (Map<String, Object> r : a.rows) Assert.isTrue((Boolean) r.get('Required'), String.valueOf(r));

        a = ask('list all custom objects');
        for (Map<String, Object> r : a.rows) Assert.isTrue((Boolean) r.get('Custom'), String.valueOf(r));
        Assert.isTrue(a.totalCount > 0);

        a = ask('what are the record types we are used for the accounts');
        Assert.areEqual('Record types of Accounts', a.title);
        Assert.areEqual(6, a.columns.size());

        Assert.areEqual('List views of Lead', ask('list views of leads').title);
        Assert.areEqual('Reports', ask('show all reports').title);
        Assert.areEqual('Dashboards', ask('which dashboards do we have').title);
        Assert.areEqual('Email templates', ask('email templates').title);
    }

    @IsTest
    static void adminTopicsNeedAnAdmin() {
        OrgSetupService.adminOverride = false;
        for (String q : new List<String>{ 'how many active users are there', 'list apex classes', 'org details' }) {
            try {
                ask(q);
                Assert.fail('expected the admin-only message: ' + q);
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains('Only Salesforce admins'), e.getMessage());
            }
        }

        OrgSetupService.adminOverride = true;
        Map<String, String> titles = new Map<String, String>{
            'how many active users are there' => 'Active users',
            'what profiles are in the org' => 'Profiles',
            'show the role hierarchy' => 'Roles',
            'list permission sets' => 'Permission sets',
            'which queues are there' => 'Queues',
            'public groups' => 'Public groups',
            'show active flows' => 'Active flows',
            'list apex classes' => 'Apex classes',
            'what apex triggers do we have' => 'Apex triggers',
            'how many licenses are used' => 'User licences'
        };
        for (String q : titles.keySet()) {
            DataAskService.Answer a = ask(q);
            Assert.areEqual(titles.get(q), a.title, q);
            Assert.areEqual(a.rows.size(), a.totalCount, q);
        }
        Assert.isTrue(ask('list apex classes').totalCount > 0);
        Assert.isTrue(ask('what profiles are in the org').totalCount > 0);
        DataAskService.Answer org = ask('org details');
        Assert.isTrue(org.title.startsWith('Org details'), org.title);
        Assert.isTrue(org.totalCount > 5, 'org facts and limits');
    }

    @IsTest
    static void unsupportedSetupSaysWhereToLook() {
        try {
            ask('validation rules on opportunity');
            Assert.fail('expected the Setup hint');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('Validation Rules'), e.getMessage());
            Assert.isTrue(e.getMessage().contains('Opportunity'), e.getMessage());
        }
        try {
            ask('what fields');
            Assert.fail('expected "Which object?"');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().startsWith('Which object?'), e.getMessage());
        }
    }

    @IsTest
    static void magicSearchRoutesSetupQuestions() {
        OrgSetupService.adminOverride = true;
        DataAskService.RoutePlan r = DataAskService.plan('list apex classes');
        Assert.areEqual('data', r.kind);
        DataAskService.Answer a = DataAskService.ask('list apex classes');
        Assert.areEqual('setup', a.source);
        Assert.isTrue(OrgSetupService.isAdmin());
        OrgSetupService.adminOverride = null;
        Assert.isNotNull(OrgSetupService.isAdmin());
    }
}
