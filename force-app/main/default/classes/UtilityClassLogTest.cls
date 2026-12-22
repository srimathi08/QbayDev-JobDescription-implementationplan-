@IsTest
private class UtilityClassLogTest {
    @IsTest
    static void logSurvivesAndIsSaved() {
        Test.startTest();
        try {
            Integer x = 1 / 0;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'UtilityClassLogTest', 'logSurvivesAndIsSaved');
            UtilityClass.createElog(e);
        }
        Test.stopTest();
        Test.getEventBus().deliver();
        List<Error_Log__c> logs = [SELECT Class_Name__c, Error_Message__c FROM Error_Log__c];
        Assert.areEqual(2, logs.size());
    }

    @IsTest
    static void loopErrorsArePublishedOnce() {
        Test.startTest();
        Integer dmlBefore = Limits.getDmlStatements();
        for (Integer i = 0; i < 60; i++) {
            try {
                Integer x = 1 / 0;
            } catch (Exception e) {
                UtilityClass.collectElog(e, 'UtilityClassLogTest', 'loopErrorsArePublishedOnce');
            }
        }
        UtilityClass.flushElogs();
        Integer dml = Limits.getDmlStatements() - dmlBefore;
        UtilityClass.flushElogs(); // nothing left: no second publish
        Test.stopTest();
        Test.getEventBus().deliver();
        Assert.isTrue(dml <= 1, 'at most one publish for the whole loop: ' + dml);
        Assert.areEqual(50, [SELECT COUNT() FROM Error_Log__c], 'capped at 50 per transaction');
    }
}