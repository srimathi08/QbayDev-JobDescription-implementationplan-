@IsTest
private class MagicSearchActionsTest {

    static Id rt(String devName) {
        return Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get(devName).getRecordTypeId();
    }

    @IsTest
    static void createOpensTheFormWithTheRecordType() {
        // 17-12-2026: this listed 27 Direct Customer accounts ("Understood by Einstein: empty")
        DataAskService.RoutePlan r = DataAskService.plan('create one account record for the record type equal to direct customers');
        Assert.areEqual('action', r.kind, 'understood: ' + r.understood);
        Assert.areEqual('create', r.action.action);
        Assert.areEqual('Account', r.action.objectApiName);
        Assert.areEqual('Direct_Customers', r.action.recordTypeDeveloperName);
        Assert.areEqual(rt('Direct_Customers'), r.action.recordTypeId);
        Assert.isTrue(r.understood.startsWith('Create a new Account'), r.understood);

        MagicSearchActions.ActionPlan p = MagicSearchActions.detect('add a new lead');
        Assert.areEqual('create', p.action);
        Assert.areEqual('Lead', p.objectApiName);
        Assert.isNull(p.recordTypeId);
    }

    @IsTest
    static void questionsAndSearchesAreNotActions() {
        Assert.isNull(MagicSearchActions.detect('how many leads did we add this week'));
        Assert.isNull(MagicSearchActions.detect('show accounts created this month'));
        Assert.isNull(MagicSearchActions.detect('Salesforce developer Chennai 5+ years'));
        Assert.isNull(MagicSearchActions.detect('create something nice'));
        Assert.isNull(MagicSearchActions.detect(''));
        Assert.areEqual('data', DataAskService.plan('show me the Direct Customers record types records').kind);
    }

    @IsTest
    static void editAndDeleteFindTheNamedRecord() {
        Account a = new Account(Name = 'TechSolutions Pvt. Ltd.', RecordTypeId = rt('Direct_Customers'));
        insert a;
        Test.setFixedSearchResults(new List<Id>{ a.Id });

        MagicSearchActions.ActionPlan p = MagicSearchActions.detect('edit account TechSolutions');
        Assert.areEqual('edit', p.action);
        Assert.areEqual('TechSolutions', p.nameSearched);
        Assert.areEqual(1, p.matches.size());
        Assert.areEqual(a.Id, p.matches[0].id);
        Assert.areEqual('Direct Customers', p.matches[0].detail);
        Assert.isTrue(p.message.contains('Pick the one to edit'), p.message);

        p = MagicSearchActions.detect('please delete the direct customers account TechSolutions');
        Assert.areEqual('delete', p.action);
        Assert.areEqual('TechSolutions', p.nameSearched);

        // no name given: ask which one
        p = MagicSearchActions.detect('update an account');
        Assert.isTrue(p.message.startsWith('Which Account?'), p.message);
        Assert.isTrue(p.matches.isEmpty());

        // nothing found
        Test.setFixedSearchResults(new List<Id>());
        p = MagicSearchActions.detect('delete account Nobody Here');
        Assert.isTrue(p.message.startsWith('No Account named "Nobody Here"'), p.message);
    }

    @IsTest
    static void deleteGoesToTheRecycleBin() {
        Account a = new Account(Name = 'Delete Me Ltd', RecordTypeId = rt('Direct_Customers'));
        insert a;
        Assert.areEqual(a.Id, MagicSearchActions.deleteRecord(a.Id));
        Assert.areEqual(0, [SELECT COUNT() FROM Account WHERE Id = :a.Id]);
        Assert.areEqual(1, [SELECT COUNT() FROM Account WHERE Id = :a.Id AND IsDeleted = TRUE ALL ROWS]);
        try {
            MagicSearchActions.deleteRecord(a.Id);
            Assert.fail('a deleted record cannot be deleted again');
        } catch (AuraHandledException e) {
            Assert.isTrue(String.isNotBlank(e.getMessage()));
        }
        try {
            MagicSearchActions.deleteRecord(null);
            Assert.fail('expected "Please pick a record."');
        } catch (AuraHandledException e) {
            Assert.areEqual('Please pick a record.', e.getMessage());
        }
    }

    @IsTest
    static void noAccessIsSaidPlainly() {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
        User u = new User(Alias = 'msact', Email = 'msact@example.com', EmailEncodingKey = 'UTF-8', LastName = 'Actions',
            LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_IN', ProfileId = p.Id, TimeZoneSidKey = 'Asia/Kolkata',
            UserName = 'msact' + System.currentTimeMillis() + '@example.com');
        insert u;
        System.runAs(u) {
            MagicSearchActions.ActionPlan a = MagicSearchActions.detect('delete campaign Spring');
            if (a != null && !Schema.SObjectType.Campaign.isDeletable()) {
                Assert.areEqual('none', a.action);
                Assert.isTrue(a.message.startsWith('You do not have access'), a.message);
            }
        }
    }
}
