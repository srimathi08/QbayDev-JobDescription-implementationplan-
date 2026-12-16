/**
 * Update rules for an existing candidate (11-12-2026, Anantha): CandidateCreationController.updateExisting.
 * Each test creates "Ravi Kumar" from a first resume, then sends a second resume and checks what changed and the summary.
 */
@IsTest
private class CandidateUpdateRulesTest {

    private static final String EMAIL = 'ravi.update.rules@example.invalid';

    private static String resume(Map<String, Object> overrides, List<String> pastCompanies, List<String> certs) {
        Map<String, Object> acc = new Map<String, Object>{
            'name' => 'Ravi Kumar', 'email' => EMAIL, 'phone' => '98765 43210',
            'experience' => '4 years', 'designation' => 'Developer', 'currentCompany' => 'Infosys',
            'currentLocation' => 'Chennai', 'degree' => 'B.E', 'college' => 'Anna University', 'languagesKnown' => 'Tamil, English',
            'summary' => 'First summary'
        };
        if (overrides != null) acc.putAll(overrides);
        if (pastCompanies != null) acc.put('pastCompanies', pastCompanies);
        List<Object> certList = new List<Object>();
        if (certs != null) for (String c : certs) certList.add(new Map<String, Object>{ 'name' => c, 'issuedBy' => 'Salesforce' });
        return JSON.serialize(new Map<String, Object>{ 'documentType' => 'Resume', 'resumes' => new List<Object>{
            new Map<String, Object>{ 'account' => acc, 'skills' => new List<Object>(), 'certifications' => certList, 'projects' => new List<Object>() } } });
    }

    private static String send(String json) {
        return CandidateCreationController.process(json, null, null, true).summary;
    }

    private static Account ravi() {
        return [SELECT Id, Name, Phone, Personal_Email__c, LinkedIn__c, Years_of_Experience__c, Experience_Years__c, Designation__c,
                       Current_Organization__c, Current_Location__c, Degree__c, College_Name__c, Languages_Known__c,
                       Past_Companies__c, Description, AI_Last_Values__c
                FROM Account WHERE Personal_Email__c = :EMAIL];
    }

    private static void first() {
        CandidateCreationController.updateRulesOverride = true;
        send(resume(null, new List<String>{ 'Wipro' }, null));
    }

    @IsTest static void sameResumeTwiceMakesNoChanges() {
        first();
        String s = send(resume(new Map<String, Object>{ 'experience' => '4+ yrs', 'currentCompany' => 'Infosys Ltd.',
            'currentLocation' => 'Chennai, Tamil Nadu', 'languagesKnown' => 'English, Tamil' }, new List<String>{ 'Wipro' }, null));
        Assert.isTrue(s.contains('Updated existing candidate Ravi Kumar: no changes'), s);
        Assert.areEqual(1, [SELECT COUNT() FROM Account WHERE Personal_Email__c = :EMAIL]);
    }

    @IsTest static void experienceGoingUpIsApplied() {
        first();
        String s = send(resume(new Map<String, Object>{ 'experience' => '5 years' }, null, null));
        Account a = ravi();
        Assert.areEqual(5, a.Experience_Years__c);
        Assert.areEqual('5 years', a.Years_of_Experience__c);
        Assert.isTrue(s.contains('Experience 4 years → 5 years'), s);
        Assert.isFalse(s.contains('decreased'), s);
    }

    @IsTest static void experienceGoingDownIsAppliedAndFlagged() {
        first();
        String s = send(resume(new Map<String, Object>{ 'experience' => '3 years' }, null, null));
        Assert.areEqual(3, ravi().Experience_Years__c);
        Assert.isTrue(s.contains('Experience 4 years → 3 years (decreased, please check)'), s);
    }

    @IsTest static void careerFieldsTakeTheLatestValues() {
        first();
        String s = send(resume(new Map<String, Object>{ 'designation' => 'Senior Developer', 'currentCompany' => 'TCS',
            'currentLocation' => 'Bangalore', 'degree' => 'M.E', 'college' => 'IIT Madras', 'languagesKnown' => 'Tamil, English, Hindi' }, null, null));
        Account a = ravi();
        Assert.areEqual('Senior Developer', a.Designation__c);
        Assert.areEqual('TCS', a.Current_Organization__c);
        Assert.areEqual('Bangalore', a.Current_Location__c);
        Assert.areEqual('M.E', a.Degree__c);
        Assert.areEqual('IIT Madras', a.College_Name__c);
        Assert.areEqual('Tamil, English, Hindi', a.Languages_Known__c);
        Assert.isTrue(a.Past_Companies__c.contains('Infosys'), 'the old company becomes a past company: ' + a.Past_Companies__c);
        Assert.isTrue(a.Past_Companies__c.contains('Wipro'), a.Past_Companies__c);
        Assert.isTrue(s.contains('Designation Developer → Senior Developer'), s);
        Assert.isTrue(s.contains('Company Infosys → TCS'), s);
        // a 7th change (new past company) makes the summary shorten the list
        s = send(resume(new Map<String, Object>{ 'designation' => 'Lead', 'currentCompany' => 'HCL', 'currentLocation' => 'Pune',
            'degree' => 'MBA', 'college' => 'XLRI', 'languagesKnown' => 'Tamil', 'experience' => '7 years' }, new List<String>{ 'Cognizant' }, null));
        Assert.isTrue(s.contains('and 2 more'), s);
    }

    @IsTest static void identityIsNeverOverwrittenButReported() {
        first();
        String s = send(resume(new Map<String, Object>{ 'phone' => '91234 56789', 'name' => 'Ravi K',
            'linkedin' => 'https://www.linkedin.com/in/ravi-update-rules' }, null, null));
        Account a = ravi();
        Assert.areEqual('Ravi Kumar', a.Name);
        Assert.areEqual('98765 43210', a.Phone);
        Assert.areEqual('https://www.linkedin.com/in/ravi-update-rules', a.LinkedIn__c, 'an empty LinkedIn is filled');
        Assert.isTrue(s.contains('Not changed: phone (a different phone 91234 56789 was found in the resume, please check)'), s);
        Assert.isTrue(s.contains('added LinkedIn'), s);
    }

    @IsTest static void anEmptyValueInTheResumeNeverBlanksAField() {
        first();
        Map<String, Object> blanks = new Map<String, Object>{ 'designation' => null, 'currentCompany' => null, 'experience' => null,
            'currentLocation' => null, 'degree' => null, 'college' => null, 'languagesKnown' => null };
        send(resume(blanks, null, null));
        Account a = ravi();
        Assert.areEqual('Developer', a.Designation__c);
        Assert.areEqual('Infosys', a.Current_Organization__c);
        Assert.areEqual(4, a.Experience_Years__c);
        Assert.areEqual('Chennai', a.Current_Location__c);
    }

    @IsTest static void aValueChangedByAPersonIsKept() {
        first();
        Account a = ravi();
        a.Current_Location__c = 'Bangalore';
        a.Experience_Years__c = 6;
        update a;
        String s = send(resume(new Map<String, Object>{ 'currentLocation' => 'Hyderabad', 'experience' => '5 years', 'designation' => 'Lead' }, null, null));
        a = ravi();
        Assert.areEqual('Bangalore', a.Current_Location__c);
        Assert.areEqual(6, a.Experience_Years__c);
        Assert.areEqual('Lead', a.Designation__c, 'fields nobody edited still update');
        Assert.isTrue(s.contains('Location (changed by a person, the resume says Hyderabad)'), s);
        Assert.isTrue(s.contains('Experience (changed by a person'), s);
        // still protected on the next resume
        s = send(resume(new Map<String, Object>{ 'currentLocation' => 'Pune' }, null, null));
        Assert.areEqual('Bangalore', ravi().Current_Location__c, s);
    }

    @IsTest static void anOlderResumeDoesNotChangeTheCareerDetails() {
        first();
        String s = send(resume(new Map<String, Object>{ 'experience' => '2 years', 'currentCompany' => 'Wipro Limited',
            'designation' => 'Trainee' }, null, null));
        Account a = ravi();
        Assert.areEqual(4, a.Experience_Years__c);
        Assert.areEqual('Developer', a.Designation__c);
        Assert.areEqual('Infosys', a.Current_Organization__c);
        Assert.isTrue(s.contains('looks like an older resume (Wipro Limited is a past company)'), s);
    }

    @IsTest static void listsAreAddedNotReplaced() {
        first();
        String s = send(resume(null, new List<String>{ 'HCL', 'wipro' }, new List<String>{ 'Salesforce Admin' }));
        Account a = ravi();
        Assert.isTrue(a.Past_Companies__c.contains('Wipro') && a.Past_Companies__c.contains('HCL'), a.Past_Companies__c);
        Assert.areEqual(1, [SELECT COUNT() FROM Certification__c WHERE Candidate_Name__c = :a.Id]);
        Assert.isTrue(s.contains('added past company HCL'), s);
        Assert.isTrue(s.contains('added 1 certification'), s);
        Assert.areEqual('First summary', a.Description, 'the summary is only filled when empty');
    }

    @IsTest static void switchOffKeepsFillBlanksOnly() {
        first();
        CandidateCreationController.updateRulesOverride = false;
        String s = send(resume(new Map<String, Object>{ 'experience' => '5 years', 'designation' => 'Senior Developer' }, null, null));
        Account a = ravi();
        Assert.areEqual(4, a.Experience_Years__c);
        Assert.areEqual('Developer', a.Designation__c);
        Assert.isTrue(s.endsWith('Updated existing candidate Ravi Kumar.'), s);
    }

    @IsTest static void aCandidateSavedBeforeTheRulesIsUpdatedAndGetsASnapshot() {
        first();
        Account a = ravi();
        a.AI_Last_Values__c = null;
        update a;
        String s = send(resume(new Map<String, Object>{ 'designation' => 'Architect' }, null, null));
        a = ravi();
        Assert.areEqual('Architect', a.Designation__c, s);
        Assert.isNotNull(a.AI_Last_Values__c);
    }

    @IsTest static void emptyFieldsAreFilled() {
        first();
        Account a = ravi();
        a.Designation__c = null;
        a.Experience_Years__c = null;
        a.Years_of_Experience__c = null;
        update a;
        String s = send(resume(new Map<String, Object>{ 'experience' => '6 years', 'designation' => 'Lead' }, null, null));
        a = ravi();
        Assert.areEqual(6, a.Experience_Years__c);
        Assert.areEqual('Lead', a.Designation__c);
        Assert.isTrue(s.contains('added Experience 6 years'), s);
        // the value the intake filled is not treated as a person's edit on the next resume
        s = send(resume(new Map<String, Object>{ 'experience' => '7 years', 'designation' => 'Lead' }, null, null));
        Assert.areEqual(7, ravi().Experience_Years__c, s);
        Assert.isFalse(s.contains('changed by a person'), s);
    }

    /** The sequence of the 14-12-2026 manual test, with past companies written the way the AI returns them. */
    @IsTest static void realAiFormatOldResumeIsCaughtAndNoDuplicatePastCompanies() {
        CandidateCreationController.updateRulesOverride = true;
        String wipro = 'Wipro (2021-01 to 2023-05) Associate Developer';
        String infosys = 'Infosys (2023-06 to 2024-02) Developer';
        send(resume(new Map<String, Object>{ 'degree' => 'B.E.' }, new List<String>{ wipro }, null));
        // resume3: moves to TCS; the AI also lists Infosys with dates
        String s = send(resume(new Map<String, Object>{ 'experience' => '3 years', 'currentCompany' => 'TCS', 'degree' => 'B.E.' },
            new List<String>{ infosys, wipro }, null));
        Account a = ravi();
        Assert.areEqual('TCS', a.Current_Organization__c);
        Assert.areEqual(wipro + ', Infosys', a.Past_Companies__c, 'Infosys is listed once: ' + s);
        Assert.isFalse(s.contains('added past company'), s);
        // resume4: degree written longer -> not a change
        s = send(resume(new Map<String, Object>{ 'experience' => '3 years', 'currentCompany' => 'TCS', 'degree' => 'B.E. Computer Science' },
            new List<String>{ infosys, wipro }, null));
        Assert.areEqual('B.E.', ravi().Degree__c, s);
        Assert.isTrue(s.contains(': no changes'), s);
        // resume5: the old Wipro resume
        s = send(resume(new Map<String, Object>{ 'experience' => '1 year', 'designation' => 'Trainee', 'currentCompany' => 'Wipro', 'degree' => 'B.E.' },
            new List<String>(), null));
        a = ravi();
        Assert.areEqual(3, a.Experience_Years__c, s);
        Assert.areEqual('Developer', a.Designation__c, s);
        Assert.areEqual('TCS', a.Current_Organization__c, s);
        Assert.isTrue(s.contains('looks like an older resume (Wipro is a past company)'), s);
        // a real degree change still updates
        s = send(resume(new Map<String, Object>{ 'experience' => '3 years', 'currentCompany' => 'TCS', 'degree' => 'M.E.' }, null, null));
        Assert.areEqual('M.E.', ravi().Degree__c, s);
        // a new past company is shown by name only
        s = send(resume(new Map<String, Object>{ 'experience' => '3 years', 'currentCompany' => 'TCS', 'degree' => 'M.E.' },
            new List<String>{ 'HCL Technologies (2019-01 to 2020-12) Intern', wipro }, null));
        Assert.isTrue(s.contains('added past company HCL Technologies'), s);
        Assert.isFalse(s.contains('(2019-01'), s);
    }

    @IsTest static void helpers() {
        Assert.areEqual('Wipro', CandidateCreationController.companyNameOf('Wipro (2021-01 to 2023-05) Associate Developer'));
        Assert.isTrue(CandidateCreationController.pastHas('Wipro (2021-01 to 2023-05) Associate Developer, Infosys', 'Wipro Ltd'));
        Assert.isFalse(CandidateCreationController.pastHas('Wipro Digital (2021) Developer', 'Wipro'));
        Assert.isTrue(CandidateCreationController.sameValue('Degree__c', 'B.E.', 'B.E. Computer Science'));
        Assert.isFalse(CandidateCreationController.sameValue('Degree__c', 'B.E.', 'M.E.'));
        Assert.isTrue(CandidateCreationController.sameValue('Current_Organization__c', 'Infosys Ltd.', 'INFOSYS'));
        Assert.isFalse(CandidateCreationController.sameValue('Designation__c', 'Developer', 'Senior Developer'));
        Assert.areEqual('infosys', CandidateCreationController.companyKey('Infosys Pvt Ltd'));
        Assert.isNull(CandidateCreationController.readSnapshot('not json'));
        Assert.isNull(CandidateCreationController.readSnapshot(null));
    }
}