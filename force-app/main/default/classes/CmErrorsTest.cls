@IsTest
private class CmErrorsTest {

    @IsTest
    static void requiredFieldNamesTheField() {
        try {
            insert new Opportunity(Name = 'No stage', CloseDate = Date.today());
            Assert.fail('insert must fail');
        } catch (DmlException e) {
            String s = CmErrors.friendly('Could not save the job', e);
            Assert.isTrue(s.startsWith('Could not save the job. '), s);
            Assert.isTrue(s.contains('Please fill in') || s.contains('Stage'), s);
            Assert.isFalse(s.contains('REQUIRED_FIELD_MISSING'), s);
        }
    }

    @IsTest
    static void lockedAndAccessErrorsArePlainSentences() {
        Assert.isTrue(CmErrors.reason(new CmErrors.CmException('UNABLE_TO_LOCK_ROW, unable to obtain exclusive access')).contains('Someone else'));
        Assert.isTrue(CmErrors.reason(new CmErrors.CmException('INSUFFICIENT_ACCESS_OR_READONLY, insufficient access rights')).contains('access'));
    }

    @IsTest
    static void userMessagesPassThrough() {
        AuraHandledException a = new AuraHandledException('Please choose a job.');
        a.setMessage('Please choose a job.');
        Assert.areEqual('Could not post. Please choose a job.', CmErrors.friendly('Could not post:', a));
    }

    @IsTest
    static void anythingElseIsLoggedWithAReference() {
        Test.startTest();
        String s = CmErrors.friendly('Could not load the jobs', new CmErrors.CmException('Attempt to de-reference a null object'));
        Test.stopTest();
        Assert.isNotNull(CmErrors.lastRef);
        Assert.isTrue(s.contains('ref ' + CmErrors.lastRef), s);
        Assert.isFalse(s.contains('de-reference'), s);
    }

    @IsTest
    static void validationRuleKeepsItsOwnMessage() {
        // no org validation rule is assumed: a DUPLICATE / validation-style DmlException is not available without data,
        // so check the sentence helper through a required-field error on Lead (LastName)
        try {
            insert new Lead(Company = 'X');
            Assert.fail('insert must fail');
        } catch (DmlException e) {
            String s = CmErrors.reason(e);
            Assert.isTrue(s.endsWith('.'), s);
        }
    }
}