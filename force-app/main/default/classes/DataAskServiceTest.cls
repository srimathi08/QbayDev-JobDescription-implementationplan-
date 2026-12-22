@IsTest
private class DataAskServiceTest {

    @TestSetup
    static void data() {
        Id clientRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Direct_Customers').getRecordTypeId();
        Account c = new Account(Name = 'Acme Client', RecordTypeId = clientRt);
        insert c;
        insert new Opportunity(Name = 'Salesforce Developer', AccountId = c.Id, StageName = 'Discovery', CloseDate = Date.today().addDays(30));
    }

    @IsTest
    static void findsTheRightObjects() {
        Assert.areEqual('Opportunity', DataAskService.pickObjects('How many opportunities were created last week?')[0]);
        Assert.isTrue(DataAskService.pickObjects('show me all accounts').contains('Account'));
        Assert.isTrue(DataAskService.pickObjects('JDs added this month').contains('Job_Description__c'));
        Assert.isTrue(DataAskService.pickObjects('interviews scheduled today').contains('Interview__c'));
        Assert.isTrue(DataAskService.pickObjects('blue sky thinking').isEmpty());
        Assert.areEqual('opportunity', DataAskService.singular('opportunities'));
        Assert.areEqual('class', DataAskService.singular('classes'));
    }

    @IsTest
    static void routesPeopleSearchesAndDataQuestions() {
        Map<String, String> expected = new Map<String, String>{
            'How many opportunities were created last week?' => 'data',
            'show me all accounts' => 'data',
            'Salesforce developer Chennai 5+ years' => 'people',
            'candidates with Apex and LWC' => 'people',
            'candidates created this month' => 'data'
        };
        for (String q : expected.keySet()) {
            Assert.areEqual(expected.get(q), DataAskService.route(q), q + ' -> ' + describe(q));
        }
    }

    static String describe(String q) {
        List<String> objects = DataAskService.pickObjects(q);
        MagicSearchRules.Plan p = MagicSearchRules.parse(q, objects);
        return 'objects ' + objects + (p == null ? ' no plan' : ' plan ' + p.objectApiName + ' conditions ' + p.conditions + ' leftover ' + p.leftover);
    }

    @IsTest
    static void schemaHintsListFieldsAndRecordTypes() {
        String s = DataAskService.describeForPrompt(new List<String>{ 'Opportunity', 'Account' });
        Assert.isTrue(s.contains('Object Opportunity'));
        Assert.isTrue(s.contains('StageName'));
        Assert.isTrue(s.contains('Candidates'), 'Account record types are listed');
    }

    @IsTest
    static void answersAQuestionWithRowsAndCount() {
        DataAskService.mockResponse = '{"soql": "SELECT Id, Name, StageName, Account.Name, CreatedDate FROM Opportunity WHERE CreatedDate = THIS_WEEK ORDER BY CreatedDate DESC LIMIT 5", "title": "Opportunities created this week", "note": ""}';
        // "zebra" is not a status, stage, date or record type, so this one goes to Einstein (the mock)
        DataAskService.Answer a = DataAskService.ask('How many zebra opportunities were created this week?');
        Assert.isTrue(a.usedAi);
        Assert.isTrue(a.understood.startsWith('Understood by Einstein'));
        Assert.areEqual('Opportunity', a.objectApiName);
        Assert.areEqual(1, a.totalCount);
        Assert.areEqual(1, a.rows.size());
        Assert.areEqual('Salesforce Developer', a.rows[0].get('Name'));
        Assert.areEqual('Acme Client', a.rows[0].get('Account_Name'));
        Assert.isTrue(a.soql.endsWith('LIMIT 200'), a.soql);
        Assert.areEqual('name', a.columns[0].type);
    }

    @IsTest
    static void unsafeOrBrokenAnswersAreRefused() {
        for (String bad : new List<String>{
            '{"soql": "DELETE FROM Opportunity"}',
            '{"soql": "SELECT Id FROM Opportunity; SELECT Id FROM Account"}',
            '{"soql": "SELECT Id, (SELECT Id FROM Contacts) FROM Account"}',
            '{"soql": "SELECT Id FROM Opportunity FOR UPDATE"}',
            '{"note": "no query"}',
            'not json'
        }) {
            DataAskService.mockResponse = bad;
            try {
                DataAskService.ask('list all opportunities');
                Assert.fail('Expected a refusal for ' + bad);
            } catch (AuraHandledException e) {
                Assert.isTrue(String.isNotBlank(e.getMessage()));
            }
        }
        try {
            DataAskService.ask('blue sky thinking');
            Assert.fail('no object');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('which records'));
        }
    }

    @IsTest
    static void countQueryDropsOrderAndLimit() {
        Assert.areEqual('SELECT COUNT() FROM Opportunity WHERE CreatedDate = LAST_WEEK',
            DataAskService.countQueryOf('SELECT Id, Name FROM Opportunity WHERE CreatedDate = LAST_WEEK ORDER BY CreatedDate DESC LIMIT 200'));
    }

    // ---------------------------------------------------------------- 09-12-2026: fixes 1, 2, 3, 13 (no AI)

    @IsTest
    static void recordTypeQuestionIsAnsweredWithoutAi() {
        // the team lead's example: before, this was a people search over candidates
        String q = 'show me the Direct Customers record types records';
        Assert.areEqual('data', DataAskService.route(q), describe(q));
        DataAskService.mockResponse = 'not json'; // would fail if Einstein were asked
        DataAskService.Answer a = DataAskService.ask('show me the Direct Customers record types records');
        Assert.isFalse(a.usedAi);
        Assert.areEqual('Account', a.objectApiName);
        Assert.areEqual(1, a.totalCount);
        Assert.areEqual('Acme Client', a.rows[0].get('Name'));
        Assert.isTrue(a.soql.contains('RecordType.DeveloperName = \'Direct_Customers\''), a.soql);
        Assert.isTrue(a.understood.contains('Direct Customers'), a.understood);
    }

    @IsTest
    static void statusStageOpenMyAndDatesAreRead() {
        DataAskService.mockResponse = 'not json';
        String q = 'my open opportunities in Discovery stage created this month';
        Assert.isTrue(MagicSearchRules.parse(q, DataAskService.pickObjects(q)).complete(), describe(q));
        DataAskService.Answer a = DataAskService.ask(q);
        Assert.isFalse(a.usedAi);
        Assert.areEqual(1, a.totalCount, a.soql);
        Assert.isTrue(a.soql.contains('StageName = \'Discovery\''), a.soql);
        Assert.isTrue(a.soql.contains('IsClosed = false'), a.soql);
        Assert.isTrue(a.soql.contains('OwnerId = '), a.soql);
        Assert.isTrue(a.soql.contains('CreatedDate = THIS_MONTH'), a.soql);

        MagicSearchRules.Plan p = MagicSearchRules.parse('opportunities closing next month', new List<String>{ 'Opportunity' });
        Assert.isTrue(p.complete());
        Assert.isTrue(String.join(p.conditions, ' ').contains('CloseDate = NEXT_MONTH'), String.join(p.conditions, ' '));
        p = MagicSearchRules.parse('leads modified in the last 7 days', new List<String>{ 'Lead' });
        Assert.isTrue(String.join(p.conditions, ' ').contains('LastModifiedDate = LAST_N_DAYS:7'), String.join(p.conditions, ' '));
        p = MagicSearchRules.parse('closed won opportunities', new List<String>{ 'Opportunity' });
        Assert.isTrue(p.complete(), String.join(p.leftover, ','));
    }

    @IsTest
    static void missingFieldQuestionsAreBlankFilters() {
        // 09-12-2026: this was a skills search for the words "without email phone linkedin url"
        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        insert new List<Account>{
            new Account(Name = 'Full Profile', RecordTypeId = candRt, Personal_Email__c = 'full@example.com', Phone = '+91 98765 43210', LinkedIn__c = 'https://www.linkedin.com/in/full'),
            new Account(Name = 'No LinkedIn', RecordTypeId = candRt, Personal_Email__c = 'nolink@example.com', Phone = '+91 98765 43211')
        };
        String q = 'Find candidates without email, phone number or LinkedIn URL.';
        DataAskService.RoutePlan r = DataAskService.plan(q);
        Assert.areEqual('data', r.kind, describe(q));
        Assert.isTrue(r.understood.contains('LinkedIn is blank'), r.understood);
        Assert.isTrue(r.understood.contains(' or '), r.understood);
        DataAskService.mockResponse = 'not json'; // would fail if Einstein were asked
        DataAskService.Answer a = DataAskService.ask(q);
        Assert.isFalse(a.usedAi);
        Assert.areEqual('Account', a.objectApiName);
        Assert.areEqual(1, a.totalCount, a.soql);
        Assert.areEqual('No LinkedIn', a.rows[0].get('Name'));
        Assert.isTrue(a.soql.contains('LinkedIn__c = null'), a.soql);
        Assert.isTrue(a.soql.contains('Phone = null'), a.soql);

        Assert.areEqual(1, DataAskService.ask('candidates without LinkedIn').totalCount);
        Assert.areEqual(0, DataAskService.ask('candidates with no phone').totalCount);
        MagicSearchRules.Plan p = MagicSearchRules.parse('opportunities without amount', new List<String>{ 'Opportunity' });
        Assert.isTrue(p.complete(), describe('opportunities without amount'));
        // only the field labelled exactly "Amount", not "Expected Amount" or other "... Amount" fields
        Assert.areEqual(new List<String>{ 'Amount = null' }, p.conditions);
        // "and" = all of them missing
        p = MagicSearchRules.parse('candidates missing phone and LinkedIn', new List<String>{ 'Account' });
        Assert.isTrue(String.join(p.conditions, ' ').contains(' AND '), String.join(p.conditions, ' '));
        // skills stay a people search
        Assert.areEqual('people', DataAskService.plan('candidates with Apex and LWC').kind);
        // "presented candidates" is the Presented Candidate object, not the Candidates record type
        q = 'presented candidates created this month';
        Assert.areEqual('data', DataAskService.plan(q).kind, describe(q));
        p = MagicSearchRules.parse(q, DataAskService.pickObjects(q));
        Assert.areEqual('Presented_Candidate__c', p.objectApiName, describe(q));
        Assert.isTrue(p.complete(), describe(q));
    }

    @IsTest
    static void peopleRecordTypesStayAPeopleSearch() {
        DataAskService.RoutePlan r = DataAskService.plan('employees with Oracle skills');
        Assert.areEqual('people', r.kind);
        Assert.areEqual(new List<String>{ 'Employee' }, r.recordTypes);
        Assert.isTrue(r.understood.contains('oracle'), r.understood);
        Assert.areEqual('people', DataAskService.plan('Salesforce developer Chennai 5+ years').kind);
        // a non-people record type with a city is a data question
        DataAskService.RoutePlan c = DataAskService.plan('channel partners in Chennai');
        Assert.areEqual('data', c.kind);
        Assert.isTrue(c.understood.contains('Channel Partners') && c.understood.contains('chennai'), c.understood);
    }

    @IsTest
    static void smallTalkIsNotSearched() {
        // 16-12-2026: voice search heard "hello hi how are you" and ran a people search for hello / hi / how / you
        for (String q : new List<String>{ 'hello hi how are you', 'Hi!', 'good morning', 'thank you', 'can you help me' }) {
            DataAskService.RoutePlan r = DataAskService.plan(q);
            Assert.areEqual('chat', r.kind, q);
            Assert.isTrue(String.isNotBlank(r.understood), q);
        }
        // a greeting with real search words is still a search
        Assert.areEqual('people', DataAskService.plan('hi, find Java developers in Chennai').kind);
        Assert.areEqual('data', DataAskService.plan('hello, how many opportunities were created last week?').kind);
        Assert.isFalse(DataAskService.isSmallTalk(''));
    }

    @IsTest
    static void recordTypeQuestionsAnswerFromSetup() {
        // 16-12-2026: this question ran a people search for "what, record, types, we, used, accounts"
        String q = 'what are the record types we are used for the accounts';
        DataAskService.RoutePlan r = DataAskService.plan(q);
        Assert.areEqual('data', r.kind, r.understood);
        Assert.isTrue(r.understood.contains('record types of Account'), r.understood);
        DataAskService.Answer a = DataAskService.ask(q);
        Assert.areEqual('Account', a.objectApiName);
        Assert.areEqual('Record types of Accounts', a.title);
        Assert.areEqual(6, a.columns.size());
        Assert.areEqual(a.rows.size(), a.totalCount);
        Assert.isFalse(a.usedAi);
        Set<String> names = new Set<String>();
        for (Map<String, Object> row : a.rows) names.add((String) row.get('DeveloperName'));
        Assert.isTrue(names.contains('Candidates'), String.join(new List<String>(names), ', '));
        // other wordings and objects
        Assert.areEqual('Opportunity', OrgSetupService.detect('record types of opportunities').objectApiName);
        Assert.areEqual('RECORD_TYPES', OrgSetupService.detect('which record types are available?').key);
        // records of one record type, and ordinary questions, are not this question
        Assert.isNull(OrgSetupService.detect('show me the Direct Customers record types records'));
        Assert.isNull(OrgSetupService.detect('Salesforce developer Chennai 5+ years'));
    }

    @IsTest
    static void asksBeforeSearchingWhenAGuessIsLikely() {
        // 17-12-2026: clear questions search straight away
        DataAskService.RoutePlan r = DataAskService.plan('Salesforce developer Chennai 5+ years');
        Assert.areEqual('people', r.kind);
        Assert.isFalse(r.confirm);
        Assert.isTrue(r.keywords.contains('salesforce'), String.join(r.keywords, ', '));
        Assert.areEqual(5, r.minYears);
        Assert.isFalse(DataAskService.plan('fields of Opportunity').confirm);
        Assert.isFalse(DataAskService.plan('hello').confirm);
        // no skill named
        r = DataAskService.plan('give me the best candidates to present');
        Assert.areEqual('people', r.kind, 'understood: ' + r.understood);
        Assert.isTrue(r.confirm);
        Assert.isTrue(r.confirmReason.contains('No skill'), r.confirmReason);
        // long question
        r = DataAskService.plan('I need a senior Salesforce developer who knows Apex and LWC and can join our Chennai team soon');
        Assert.areEqual('people', r.kind, 'understood: ' + r.understood);
        Assert.isTrue(r.confirm);
        Assert.isTrue(r.confirmReason.contains('long question'), r.confirmReason);
        // Einstein would write the query
        r = DataAskService.plan('opportunities for banking clients with big budgets');
        Assert.areEqual('data', r.kind, 'understood: ' + r.understood);
        Assert.isTrue(r.confirm);
        Assert.isTrue(r.confirmReason.contains('1 AI call'), r.confirmReason);
        // setup answers say which topic they are, for the recommended next questions
        Assert.areEqual('FIELDS', DataAskService.ask('fields of Opportunity').setupTopic);
    }

    @IsTest
    static void einsteinIsCalledOnlyAfterTheUserConfirms() {
        // 22-12-2026 (CM-MSR-008): pronouns are not left over, so this is answered by the rules (no AI, no confirm)
        String q = 'How many open Resourcing jobs do we have?';
        DataAskService.RoutePlan r = DataAskService.plan(q);
        Assert.areEqual('data', r.kind, r.understood);
        Assert.isFalse(r.confirm, r.understood);
        DataAskService.mockResponse = 'not json'; // would fail if Einstein were asked
        Assert.isFalse(DataAskService.askChecked(q, false).usedAi);

        // a record type with unread words: the plan asks first, and the server refuses Einstein without consent
        q = 'opportunities with Resourcing record type and zebra';
        r = DataAskService.plan(q);
        Assert.areEqual('data', r.kind, r.understood);
        Assert.isTrue(r.usesAi, r.understood);
        Assert.isTrue(r.confirm, r.understood);
        Assert.isTrue(r.confirmReason.contains('1 AI call'), r.confirmReason);
        DataAskService.Answer a = DataAskService.askChecked(q, false);
        Assert.isTrue(a.needsAiConfirm);
        Assert.isFalse(a.usedAi);
        Assert.isTrue(a.rows.isEmpty());
        Assert.isTrue(a.confirmReason.contains('1 AI call'), a.confirmReason);

        // after "Yes, search" Einstein writes the query
        DataAskService.mockResponse = '{"soql": "SELECT Id, Name FROM Opportunity LIMIT 5", "title": "Opportunities", "note": ""}';
        a = DataAskService.askChecked('How many zebra opportunities were created this week?', true);
        Assert.isTrue(a.usedAi);
        Assert.isFalse(a.needsAiConfirm);
    }

    @IsTest
    static void unclearQuestionsAskPeopleOrRecords() {
        // 16-12-2026 (rules only): no record words and nothing people-like = the user chooses, no wrong people search
        DataAskService.RoutePlan r = DataAskService.plan('blue sky thinking');
        Assert.areEqual('unclear', r.kind, r.understood);
        Assert.isTrue(r.understood.contains('people'), r.understood);
        // people words, job titles, experience or a known skill name keep the people search
        Assert.areEqual('people', DataAskService.plan('Salesforce developer Chennai 5+ years').kind);
        Assert.areEqual('people', DataAskService.plan('who knows Kubernetes').kind);
        Assert.areEqual('people', DataAskService.plan('3 years Java').kind);
        insert new Employee_Skill__c(Name = 'Mulesoft');
        Assert.areEqual('people', DataAskService.plan('Mulesoft').kind);
    }

    @IsTest
    static void unknownWordsGoToEinstein() {
        MagicSearchRules.Plan p = MagicSearchRules.parse('opportunities for banking clients with big budgets', new List<String>{ 'Opportunity' });
        Assert.isFalse(p.complete());
        Assert.isTrue(p.leftover.contains('banking'), String.join(p.leftover, ','));
        Assert.isNull(MagicSearchRules.parse('blue sky thinking', new List<String>()));
        Assert.areEqual(new List<String>{ 'direct', 'customer' }, MagicSearchRules.words('Direct Customers'));
    }

    @IsTest
    static void listViewIsOffered() {
        MagicSearchRules.Plan p = new MagicSearchRules.Plan();
        p.objectApiName = 'Opportunity';
        p.listViewHint = 'zzz no such view';
        ListView v = MagicSearchRules.listViewFor(p);
        // every org has an "All Opportunities" view; tests can read list views
        if (v != null) Assert.isTrue(v.DeveloperName.startsWithIgnoreCase('All'), v.DeveloperName);
        DataAskService.Answer a = DataAskService.ask('open opportunities');
        Assert.areEqual(v == null ? null : v.DeveloperName, a.listViewApiName);
        Assert.isFalse(a.listViewExact);
    }
}