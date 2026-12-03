@IsTest
private class InterviewServiceTest {

    @TestSetup
    static void setup() {
        Id candRt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
        insert new List<Account>{
            new Account(Name = 'Cand One', RecordTypeId = candRt),
            new Account(Name = 'Cand Two', RecordTypeId = candRt),
            new Account(Name = 'Panel Person', RecordTypeId = candRt),
            new Account(Name = 'Bad Cand', RecordTypeId = candRt, Status__c = 'Blacklist')
        };
        insert new Opportunity(Name = 'Interview Job', StageName = 'Prospecting', CloseDate = Date.today().addDays(30));
    }

    static Account acc(String name) {
        return [SELECT Id FROM Account WHERE Name = :name LIMIT 1];
    }

    static Interview__c newInterview(String candidate, Datetime at, String round) {
        return new Interview__c(
            Candidate_Name__c = acc(candidate).Id,
            Opportunity__c = [SELECT Id FROM Opportunity LIMIT 1].Id,
            Interviewer_Name__c = acc('Panel Person').Id,
            Interview_Round__c = round,
            Interview_Mode__c = 'Online',
            Scheduled_Date_Time__c = at
        );
    }

    static String saveError(SObject record, Boolean isInsert) {
        Database.SaveResult r = isInsert ? Database.insert(record, false) : Database.update(record, false);
        return r.isSuccess() ? null : r.getErrors()[0].getMessage();
    }

    @IsTest
    static void newInterviewGetsScheduledStage() {
        Interview__c i = newInterview('Cand One', Datetime.now().addDays(2), 'Technical Round 1');
        insert i;
        i = [SELECT Interview_Stage__c, Reschedule_Count__c FROM Interview__c WHERE Id = :i.Id];
        System.assertEquals(InterviewService.STAGE_SCHEDULED, i.Interview_Stage__c);
        System.assertEquals(0, i.Reschedule_Count__c);
    }

    @IsTest
    static void rescheduleKeepsHistory() {
        Datetime first = Datetime.now().addDays(2);
        Interview__c i = newInterview('Cand One', first, 'Technical Round 1');
        insert i;

        // moving without a reason is blocked
        i.Scheduled_Date_Time__c = first.addDays(1);
        System.assert(saveError(i, false).contains('Say why the interview is moved'), 'reason required');

        i.Reschedule_Reason__c = 'Candidate unwell';
        i.Rescheduled_By__c = 'Candidate';
        update i;
        i = [SELECT Interview_Stage__c, Reschedule_Count__c, Original_Date_Time__c, Scheduled_Date_Time__c FROM Interview__c WHERE Id = :i.Id];
        System.assertEquals(InterviewService.STAGE_RESCHEDULED, i.Interview_Stage__c);
        System.assertEquals(1, i.Reschedule_Count__c);
        System.assertEquals(first, i.Original_Date_Time__c);

        // second move keeps the first time
        i.Scheduled_Date_Time__c = first.addDays(3);
        i.Reschedule_Reason__c = 'Client panel busy';
        i.Rescheduled_By__c = 'Client';
        update i;
        i = [SELECT Reschedule_Count__c, Original_Date_Time__c FROM Interview__c WHERE Id = :i.Id];
        System.assertEquals(2, i.Reschedule_Count__c);
        System.assertEquals(first, i.Original_Date_Time__c);
    }

    @IsTest
    static void pastTimeIsBlockedForNewBookings() {
        Interview__c i = newInterview('Cand One', Datetime.now().addHours(-3), 'Technical Round 1');
        System.assert(saveError(i, true).contains('future'), 'past time blocked');
        // a finished interview can still be recorded with a past time
        Interview__c done = newInterview('Cand Two', Datetime.now().addDays(-1), 'Screening');
        done.Interview_Stage__c = 'Interview Completed';
        done.Rating__c = '4';
        System.assertEquals(null, saveError(done, true));
    }

    @IsTest
    static void roundModeReasonAndRatingRules() {
        Interview__c noRound = newInterview('Cand One', Datetime.now().addDays(2), null);
        System.assert(saveError(noRound, true).contains('round'), 'round required');

        Interview__c i = newInterview('Cand One', Datetime.now().addDays(2), 'Technical Round 1');
        insert i;
        i.Interview_Stage__c = 'No Show';
        System.assert(saveError(i, false).contains('reason'), 'reason required for No Show');
        i.Stage_Reason__c = 'Did not join the call';
        System.assertEquals(null, saveError(i, false));

        i.Interview_Stage__c = 'Interview Completed';
        System.assert(saveError(i, false).contains('rating'), 'rating required to complete');
        i.Rating__c = '3';
        System.assertEquals(null, saveError(i, false));
    }

    @IsTest
    static void duplicateOpenInterviewIsBlocked() {
        insert newInterview('Cand One', Datetime.now().addDays(2), 'Technical Round 1');
        Interview__c again = newInterview('Cand One', Datetime.now().addDays(5), 'Technical Round 1');
        System.assert(saveError(again, true).contains('already has an open Technical Round 1'), 'duplicate blocked');
        // next round is fine
        Interview__c next = newInterview('Cand One', Datetime.now().addDays(5), 'Technical Round 2');
        System.assertEquals(null, saveError(next, true));
    }

    @IsTest
    static void doubleBookingIsBlocked() {
        Datetime at = Datetime.now().addDays(2);
        insert newInterview('Cand One', at, 'Technical Round 1');
        // same interviewer 30 minutes later, other candidate
        Interview__c clash = newInterview('Cand Two', at.addMinutes(30), 'Technical Round 1');
        System.assert(saveError(clash, true).contains('interviewer already has another interview'), 'interviewer double booking');
        // two hours later is fine
        Interview__c ok = newInterview('Cand Two', at.addHours(2), 'Technical Round 1');
        System.assertEquals(null, saveError(ok, true));
    }

    @IsTest
    static void sameSaveClashIsBlocked() {
        Datetime at = Datetime.now().addDays(3);
        List<Interview__c> both = new List<Interview__c>{
            newInterview('Cand One', at, 'Screening'),
            newInterview('Cand Two', at.addMinutes(15), 'Screening')
        };
        List<Database.SaveResult> rs = Database.insert(both, false);
        System.assert(!rs[0].isSuccess() || !rs[1].isSuccess(), 'clash inside one save is caught');
    }

    @IsTest
    static void blacklistedCandidateIsBlocked() {
        Interview__c i = newInterview('Bad Cand', Datetime.now().addDays(2), 'Screening');
        System.assert(saveError(i, true).contains('blacklisted'), 'blacklisted blocked');
    }

    @IsTest
    static void presentedStatusIsNoLongerReset() {
        Opportunity opp = [SELECT Id FROM Opportunity LIMIT 1];
        Presented_Candidate__c pc = new Presented_Candidate__c(Candidate_Name__c = acc('Cand One').Id, Opportunity__c = opp.Id,
            Status__c = 'Presented', Client_Interview_Date_Time__c = Datetime.now().addDays(2));
        insert pc;
        System.assertEquals('Client Interview Scheduled', [SELECT Status__c FROM Presented_Candidate__c WHERE Id = :pc.Id].Status__c,
            'entering the date still schedules');

        pc.Status__c = 'Client Interview Completed';
        System.assert(saveError(pc, false).contains('result'), 'result required when completed');
        pc.Client_Interview_Result__c = 'Selected';
        update pc;
        System.assertEquals('Client Interview Completed', [SELECT Status__c FROM Presented_Candidate__c WHERE Id = :pc.Id].Status__c,
            'completed is kept (was reset before 30-11-2026)');

        pc.Status__c = 'Joined';
        System.assert(saveError(pc, false).contains('joining date'), 'joining date required');
        pc.Joining_Date__c = Date.today().addDays(10);
        update pc;
        System.assertEquals('Joined', [SELECT Status__c FROM Presented_Candidate__c WHERE Id = :pc.Id].Status__c);
    }
}
