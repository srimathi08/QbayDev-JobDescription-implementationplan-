public with sharing class OpportunityMatchHelper {
    
    public class MatchResult {
        @AuraEnabled public Integer score;
        @AuraEnabled public String explanation;
    }

    // ----------------------------
    // Generate Matches for Subset (main logic)
    // ----------------------------
    public static void generateMatchesForSubset(Id opportunityId, List<Id> accountIds) {
        List<Job_Match__c> insertedMatches = new List<Job_Match__c>();

        // Step 1: Get Opportunity details
        Opportunity opp = [
            SELECT Id, Job_Description__c, Skills_Required__c, Experience_Required__c,Role_Required__c,Required_Qualifications__c 
            FROM Opportunity
            WHERE Id = :opportunityId
            LIMIT 1
        ];
        String jobDescription   = String.isNotBlank(opp.Job_Description__c) ? opp.Job_Description__c : '';
        String skillsRequired   = String.isNotBlank(opp.Skills_Required__c) ? opp.Skills_Required__c : '';
        String expRequired      = String.isNotBlank(opp.Experience_Required__c) ? opp.Experience_Required__c : '';


        // Step 2: Fetch given Accounts only
        List<Account> accounts = [
            SELECT Id, Name, Years_of_Experience__c,Designation__c,Description, 
                   (SELECT Skill_Name__c, Employee_Name__r.Name FROM Employee_Skills__r),
                   (SELECT Name, Candidate_Name__r.Name FROM Certifications__r),
                   (SELECT Project_Name__c, Skills_Applied__c, Tools_Used__c,Achievements__c ,Action__c,Learning_Outcome__c,
                    Responsibilities__c,Result__c, Employee_Name__r.Name FROM Project_Experiences__r)
            FROM Account
            WHERE Id IN :accountIds
AND Status__c != 'Blacklist'
AND (Availability_for_New_Project__c IN ('Immediately Available', 'Available in 1 Week', 'Available in 2 Weeks')
           OR Availability_for_New_Project__c = NULL)
        ];

        // Step 3: Loop through accounts
        for (Account acc : accounts) {
            try {
                String candidateName = acc.Name;
                String candidateExperience = acc.Years_of_Experience__c != null ? String.valueOf(acc.Years_of_Experience__c) : '0';

                String skills = '';
                for (Employee_Skill__c skill : acc.Employee_Skills__r) {
                    if (skill.Skill_Name__c != null) {
                        skills += (skill.Employee_Name__r != null ? skill.Employee_Name__r.Name + ' - ' : '') + skill.Skill_Name__c + ', ';
                    }
                }

                String certifications = '';
                for (Certification__c cert : acc.Certifications__r) {
                    certifications += (cert.Candidate_Name__r != null ? cert.Candidate_Name__r.Name + ' - ' : '') + cert.Name + ', ';
                }

              /*  String projectExperience = '';
                for (Project_Experience__c proj : acc.Project_Experiences__r) {
                    projectExperience += 
                        (proj.Employee_Name__r != null ? proj.Employee_Name__r.Name + ': ' : '') +
                        'Skills Applied=' + (proj.Skills_Applied__c != null ? proj.Skills_Applied__c : '') +
                        ', Tools Used=' + (proj.Tools_Used__c != null ? proj.Tools_Used__c : '') + '\n';
                }*/

                  // Project Experience (✅ Includes your new fields)
String projectExperience = '';
if (acc.Project_Experiences__r != null) {
    for (Project_Experience__c proj : acc.Project_Experiences__r) {
        projectExperience += 
            (proj.Employee_Name__r != null ? proj.Employee_Name__r.Name + ': ' : '') +
            (proj.Project_Name__c != null ? 'Project=' + proj.Project_Name__c + ', ' : '') +
            (proj.Skills_Applied__c != null ? 'Skills Applied=' + proj.Skills_Applied__c + ', ' : '') +
            (proj.Tools_Used__c != null ? 'Tools Used=' + proj.Tools_Used__c + ', ' : '') +
            (proj.Achievements__c != null ? 'Achievements=' + proj.Achievements__c + ', ' : '') +
            (proj.Action__c != null ? 'Action=' + proj.Action__c + ', ' : '') +
            (proj.Learning_Outcome__c != null ? 'Learning Outcome=' + proj.Learning_Outcome__c + ', ' : '') +
            (proj.Responsibilities__c != null ? 'Responsibilities=' + proj.Responsibilities__c + ', ' : '') +
            (proj.Result__c != null ? 'Result=' + proj.Result__c : '') + '\n';
    }
}
                // ----------------------------
                // Group fields into 5 inputs
                // ----------------------------
              /* String opportunityDetails = 
              'Job Description: ' + jobDescription + '\n' +
              'Skills Required: ' + skillsRequired + '\n' +
             'Experience Required: ' + expRequired + ' years\n' +
             'Role Required: ' + (opp.Role_Required__c != null ? opp.Role_Required__c : '') + '\n' +
'Qualifications Required: ' + (opp.Required_Qualifications__c != null ? opp.Required_Qualifications__c : '')+ '\n';  */ 


/*String opportunityDetails =
    (String.isNotBlank(jobDescription) ? jobDescription + ' ' : '') +
    (String.isNotBlank(skillsRequired) ? skillsRequired + ' ' : '') +
    (String.isNotBlank(opp.Role_Required__c) ? opp.Role_Required__c + ' ' : '') +
    (String.isNotBlank(opp.Required_Qualifications__c) ? opp.Required_Qualifications__c : '');  */

String opportunityDetails =
    '--- JOB DESCRIPTION ---\n' +
    (String.isNotBlank(jobDescription) ? jobDescription + '\n' : '') +
    '\n--- SKILLS REQUIRED ---\n' +
    (String.isNotBlank(skillsRequired) ? skillsRequired + '\n' : '') +
    '\n--- ROLE REQUIRED ---\n' +
    (String.isNotBlank(opp.Role_Required__c) ? opp.Role_Required__c + '\n' : '') +
    '\n--- QUALIFICATIONS ---\n' +
    (String.isNotBlank(opp.Required_Qualifications__c) ? opp.Required_Qualifications__c : '');


                String candidateProfile =
    '--- CANDIDATE PROFILE ---\n' +
    'Name: ' + acc.Name + '\n' +
    'Years of Experience: ' +
        (acc.Years_of_Experience__c != null ? acc.Years_of_Experience__c : '') + '\n' +
    'Designation: ' + (acc.Designation__c != null ? acc.Designation__c : '') + '\n\n' +
    '--- DESCRIPTION ---\n' +
    (acc.Description != null ? acc.Description : '') + '\n';

                // Step 4: Call Einstein LLM with grouped inputs
                String jsonResult = getCandidateJobMatch(
                    opportunityDetails,
                    candidateProfile,
                    skills,
                    certifications,
                    projectExperience
                );

                String cleanedJson = cleanJson(jsonResult);

                Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(cleanedJson);
                Integer score = parsed.containsKey('score') ? Integer.valueOf(parsed.get('score')) : 0;
                String explanation = parsed.containsKey('explanation') ? (String)parsed.get('explanation') : 'No explanation provided.';

                Job_Match__c match = new Job_Match__c(
                    Candidate_Name__c = acc.Id,
                    Opportunity_Name__c = opportunityId,
                    Match_Score__c = score,
                    Explanation__c = explanation
                );

                insertedMatches.add(match);

            } catch (Exception e) {
                UtilityClass.collectElog(e, 'OpportunityMatchHelper', 'generateMatchesForSubset'); // logged after the loop
                System.debug('❌ Error processing Account ' + acc.Id + ': ' + e.getMessage());
            }
        }
        UtilityClass.flushElogs();

        // Step 5: Insert Job_Match__c
        if (!insertedMatches.isEmpty()) {
            try {
                insert insertedMatches;
                System.debug('✅ Inserted ' + insertedMatches.size() + ' Job_Match__c records');
            } catch (Exception e) {
                UtilityClass.createElog(e, 'OpportunityMatchHelper', 'generateMatchesForSubset');
                System.debug('❌ Insert failed: ' + e.getMessage());
            }
        }
    }

    // ----------------------------
    // Einstein API Call
    // ----------------------------
    @AuraEnabled
    public static String getCandidateJobMatch(
        String opportunityDetails,
        String candidateProfile,
        String skills,
        String certifications,
        String projectExperience
    ) {
        System.debug('Entered getCandidateJobMatch');
        try {
            Map<String, ConnectApi.WrappedValue> inputParams = new Map<String, ConnectApi.WrappedValue>();

            ConnectApi.WrappedValue oppDetailsVal = new ConnectApi.WrappedValue();
oppDetailsVal.value = opportunityDetails;
inputParams.put('Input:Opportunity_Details', oppDetailsVal);

ConnectApi.WrappedValue candidateProfileVal = new ConnectApi.WrappedValue();
candidateProfileVal.value = candidateProfile;
inputParams.put('Input:Candidate_Profile', candidateProfileVal);

ConnectApi.WrappedValue skillsVal = new ConnectApi.WrappedValue();
skillsVal.value = skills;
inputParams.put('Input:Candidate_Skills', skillsVal);

ConnectApi.WrappedValue certsVal = new ConnectApi.WrappedValue();
certsVal.value = certifications;
inputParams.put('Input:Candidate_Certifications', certsVal);

ConnectApi.WrappedValue projectsVal = new ConnectApi.WrappedValue();
projectsVal.value = projectExperience;
inputParams.put('Input:Candidate_Projects', projectsVal);


            ConnectApi.EinsteinPromptTemplateGenerationsInput input = new ConnectApi.EinsteinPromptTemplateGenerationsInput();
            input.inputParams = inputParams;
            input.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
            input.additionalConfig.numGenerations = 1;
            input.additionalConfig.enablePiiMasking = true;
            input.additionalConfig.applicationName = 'PromptTemplateGenerationsInvocable';
            input.isPreview = false;

            ConnectApi.EinsteinPromptTemplateGenerationsRepresentation output =
                ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate('Profile_Match', input);

            return output.generations[0].text;

        } catch (Exception e) {
            UtilityClass.createElog(e, 'OpportunityMatchHelper', 'getCandidateJobMatch');
            return '{"score":0, "explanation":"Error: ' + e.getMessage().replace('"','') + '"}';
        }
    }

    // ----------------------------
    // Utility: Clean JSON
    // ----------------------------
    public static String cleanJson(String response) {
        response = response.replaceAll('```json', '');
        response = response.replaceAll('```', '');
        response = response.replaceAll('\u00A0', ' ');
        return response.trim();
    }

    // ----------------------------
    // Get All Matches
    // ----------------------------
    @AuraEnabled(cacheable=true)
    public static List<Job_Match__c> getAllMatches(Id opportunityId) {
        return [
            SELECT Id, Match_Score__c, Explanation__c, Candidate_Name__r.Name
            FROM Job_Match__c
            WHERE Opportunity_Name__c = :opportunityId
            AND Match_Score__c >= 6
            ORDER BY CreatedDate DESC
 //ORDER BY Match_Score__c DESC NULLS LAST
        ];
    }

    // ----------------------------
    // Get Interview by Candidate
    // ----------------------------
    @AuraEnabled
    public static Interview__c getInterviewByCandidate(Id candidateId) {
        return [
            SELECT Id, Candidate_Name__r.Name, Interviewer_Name__c,
                   Scheduled_Date_Time__c, Opportunity__r.Name, Job_Description__c
            FROM Interview__c
            WHERE Candidate_Name__c = :candidateId
            LIMIT 1
        ];
    }

    // ----------------------------
    // Get Opportunity Details
    // ----------------------------
    @AuraEnabled(cacheable=true)
    public static Opportunity getOpportunityDetails(Id opportunityId) {
        return [
            SELECT Id, Job_Description__c, Skills_Required__c, Experience_Required__c
            FROM Opportunity
            WHERE Id = :opportunityId
            LIMIT 1
        ];
    }

    // ----------------------------
    // Create Interview (Map-based)
    // ----------------------------
    @AuraEnabled
    public static void createInterviewRecord(Map<String, Object> interviewData) {
        Interview__c interview = new Interview__c();
        interview.Candidate_Name__c = (Id)interviewData.get('Candidate_Name__c');
        interview.Interviewer_Name__c = (String)interviewData.get('Interviewer_Name__c');
        interview.Scheduled_Date_Time__c = (Datetime)interviewData.get('Scheduled_Date_Time__c');
        interview.Opportunity__c = (Id)interviewData.get('Opportunity__c');
        interview.Job_Description__c = (String)interviewData.get('Job_Description__c');
        // 30-11-2026: round and mode are required on new interviews; this old entry point uses safe defaults
        interview.Interview_Round__c = interviewData.containsKey('Interview_Round__c') ? (String) interviewData.get('Interview_Round__c') : 'Screening';
        interview.Interview_Mode__c = interviewData.containsKey('Interview_Mode__c') ? (String) interviewData.get('Interview_Mode__c') : 'Online';
        insert interview;
    }

    // ----------------------------
    // Save Interview (field-based)
    // ----------------------------
    @AuraEnabled
    public static void saveInterview(String email, Id interviewerId, Datetime scheduledDateTime,
                                     Id candidateId, Id opportunityId, String jobDescription) {
        System.debug('✅ Entered saveInterview');
        try {
            if (String.isBlank(email)) throw new AuraHandledException('Email is required.');
            if (interviewerId == null) throw new AuraHandledException('Interviewer ID is required.');
            if (scheduledDateTime == null) throw new AuraHandledException('Scheduled date and time is required.');
            if (candidateId == null) throw new AuraHandledException('Candidate ID is required.');
            if (opportunityId == null) throw new AuraHandledException('Opportunity ID is required.');

            Interview__c interview = new Interview__c();
            interview.Interviewer_Name__c = interviewerId;
            interview.Scheduled_Date_Time__c = scheduledDateTime;
            interview.Candidate_Name__c = candidateId;
            interview.Opportunity__c = opportunityId;
            interview.Job_Description__c = jobDescription;
            interview.Interview_Round__c = 'Screening'; // 30-11-2026: required on new interviews
            interview.Interview_Mode__c = 'Online';

            insert interview;
            System.debug('✅ Interview inserted successfully: ' + interview.Id);

        } catch (Exception e) {
            UtilityClass.createElog(e, 'OpportunityMatchHelper', 'saveInterview');
            System.debug('❌ Error in saveInterview: ' + e.getMessage());
            throw new AuraHandledException('Failed to save interview: ' + e.getMessage());
        }
    }
}



/*public with sharing class OpportunityMatchHelper {
    
    public class MatchResult {
        @AuraEnabled public Integer score;
        @AuraEnabled public String explanation;
    }

    // ----------------------------
    // Generate Matches for Subset (main logic)
    // ----------------------------
    public static void generateMatchesForSubset(Id opportunityId, List<Id> accountIds) {
        List<Job_Match__c> insertedMatches = new List<Job_Match__c>();

        // Step 1: Get Opportunity details
        Opportunity opp = [
            SELECT Id, Job_Description__c, Skills_Required__c, Experience_Required__c,Role_Required__c,Required_Qualifications__c 
            FROM Opportunity
            WHERE Id = :opportunityId
            LIMIT 1
        ];
        String jobDescription   = String.isNotBlank(opp.Job_Description__c) ? opp.Job_Description__c : '';
        String skillsRequired   = String.isNotBlank(opp.Skills_Required__c) ? opp.Skills_Required__c : '';
        String expRequired      = String.isNotBlank(opp.Experience_Required__c) ? opp.Experience_Required__c : '';


        // Step 2: Fetch given Accounts only
        List<Account> accounts = [
            SELECT Id, Name, Years_of_Experience__c,Designation__c,
                   (SELECT Skill_Name__c, Employee_Name__r.Name FROM Employee_Skills__r),
                   (SELECT Name, Candidate_Name__r.Name FROM Certifications__r),
                   (SELECT Project_Name__c, Skills_Applied__c, Tools_Used__c,Achievements__c ,Action__c,Learning_Outcome__c,
                    Responsibilities__c,Result__c, Employee_Name__r.Name FROM Project_Experiences__r)
            FROM Account
            WHERE Id IN :accountIds
 AND RecordType.DeveloperName IN ('Employee','Candidates','Contractor')
        ];

        // Step 3: Loop through accounts
        for (Account acc : accounts) {
            try {
                String candidateName = acc.Name;
                String candidateExperience = acc.Years_of_Experience__c != null ? String.valueOf(acc.Years_of_Experience__c) : '0';

                String skills = '';
                for (Employee_Skill__c skill : acc.Employee_Skills__r) {
                    if (skill.Skill_Name__c != null) {
                        skills += (skill.Employee_Name__r != null ? skill.Employee_Name__r.Name + ' - ' : '') + skill.Skill_Name__c + ', ';
                    }
                }

                String certifications = '';
                for (Certification__c cert : acc.Certifications__r) {
                    certifications += (cert.Candidate_Name__r != null ? cert.Candidate_Name__r.Name + ' - ' : '') + cert.Name + ', ';
                }

              
                  // Project Experience (✅ Includes your new fields)
String projectExperience = '';
if (acc.Project_Experiences__r != null) {
    for (Project_Experience__c proj : acc.Project_Experiences__r) {
        projectExperience += 
            (proj.Employee_Name__r != null ? proj.Employee_Name__r.Name + ': ' : '') +
            (proj.Project_Name__c != null ? 'Project=' + proj.Project_Name__c + ', ' : '') +
            (proj.Skills_Applied__c != null ? 'Skills Applied=' + proj.Skills_Applied__c + ', ' : '') +
            (proj.Tools_Used__c != null ? 'Tools Used=' + proj.Tools_Used__c + ', ' : '') +
            (proj.Achievements__c != null ? 'Achievements=' + proj.Achievements__c + ', ' : '') +
            (proj.Action__c != null ? 'Action=' + proj.Action__c + ', ' : '') +
            (proj.Learning_Outcome__c != null ? 'Learning Outcome=' + proj.Learning_Outcome__c + ', ' : '') +
            (proj.Responsibilities__c != null ? 'Responsibilities=' + proj.Responsibilities__c + ', ' : '') +
            (proj.Result__c != null ? 'Result=' + proj.Result__c : '') + '\n';
    }
}
                // ----------------------------
                // Group fields into 5 inputs
                // ----------------------------
               String opportunityDetails = 
              'Job Description: ' + jobDescription + '\n' +
              'Skills Required: ' + skillsRequired + '\n' +
             'Experience Required: ' + expRequired + ' years\n' +
             'Role Required: ' + (opp.Role_Required__c != null ? opp.Role_Required__c : '') + '\n' +
'Qualifications Required: ' + (opp.Required_Qualifications__c != null ? opp.Required_Qualifications__c : '');
                String candidateProfile = 
               'Name: ' + candidateName + '\n' +
               'Years of Experience: ' + candidateExperience + '\n' +
               'Designation: ' + (acc.Designation__c != null ? acc.Designation__c : '');


                // Step 4: Call Einstein LLM with grouped inputs
                String jsonResult = getCandidateJobMatch(
                    opportunityDetails,
                    candidateProfile,
                    skills,
                    certifications,
                    projectExperience
                );

                String cleanedJson = cleanJson(jsonResult);

                Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(cleanedJson);
                Integer score = parsed.containsKey('score') ? Integer.valueOf(parsed.get('score')) : 0;
                String explanation = parsed.containsKey('explanation') ? (String)parsed.get('explanation') : 'No explanation provided.';
               String domain = parsed.containsKey('domain') ? (String)parsed.get('domain') : 'Unknown';

                Job_Match__c match = new Job_Match__c(
                    Candidate_Name__c = acc.Id,
                    Opportunity_Name__c = opportunityId,
                    Match_Score__c = score,
                    Explanation__c = explanation,
                    Domain__c = domain  //new line 
                );

                insertedMatches.add(match);

            } catch (Exception e) {
                UtilityClass.collectElog(e, 'OpportunityMatchHelper', 'generateMatchesForSubset'); // logged after the loop
                System.debug('❌ Error processing Account ' + acc.Id + ': ' + e.getMessage());
            }
        }
        UtilityClass.flushElogs();

        // Step 5: Insert Job_Match__c
        if (!insertedMatches.isEmpty()) {
            try {
                insert insertedMatches;
                System.debug('✅ Inserted ' + insertedMatches.size() + ' Job_Match__c records');
            } catch (Exception e) {
                UtilityClass.createElog(e, 'OpportunityMatchHelper', 'generateMatchesForSubset');
                System.debug('❌ Insert failed: ' + e.getMessage());
            }
        }
    }

    // ----------------------------
    // Einstein API Call
    // ----------------------------
    @AuraEnabled
    public static String getCandidateJobMatch(
        String opportunityDetails,
        String candidateProfile,
        String skills,
        String certifications,
        String projectExperience
    ) {
        System.debug('Entered getCandidateJobMatch');
        try {
            Map<String, ConnectApi.WrappedValue> inputParams = new Map<String, ConnectApi.WrappedValue>();

            ConnectApi.WrappedValue oppDetailsVal = new ConnectApi.WrappedValue();
oppDetailsVal.value = opportunityDetails;
inputParams.put('Input:Opportunity_Details', oppDetailsVal);

ConnectApi.WrappedValue candidateProfileVal = new ConnectApi.WrappedValue();
candidateProfileVal.value = candidateProfile;
inputParams.put('Input:Candidate_Profile', candidateProfileVal);

ConnectApi.WrappedValue skillsVal = new ConnectApi.WrappedValue();
skillsVal.value = skills;
inputParams.put('Input:Candidate_Skills', skillsVal);

ConnectApi.WrappedValue certsVal = new ConnectApi.WrappedValue();
certsVal.value = certifications;
inputParams.put('Input:Candidate_Certifications', certsVal);

ConnectApi.WrappedValue projectsVal = new ConnectApi.WrappedValue();
projectsVal.value = projectExperience;
inputParams.put('Input:Candidate_Projects', projectsVal);


            ConnectApi.EinsteinPromptTemplateGenerationsInput input = new ConnectApi.EinsteinPromptTemplateGenerationsInput();
            input.inputParams = inputParams;
            input.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
            input.additionalConfig.numGenerations = 1;
            input.additionalConfig.enablePiiMasking = true;
            input.additionalConfig.applicationName = 'PromptTemplateGenerationsInvocable';
            input.isPreview = false;

            ConnectApi.EinsteinPromptTemplateGenerationsRepresentation output =
                ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate('Profile_Match', input);

            return output.generations[0].text;

        } catch (Exception e) {
            UtilityClass.createElog(e, 'OpportunityMatchHelper', 'getCandidateJobMatch');
            return '{"score":0, "explanation":"Error: ' + e.getMessage().replace('"','') + '"}';
        }
    }

    // ----------------------------
    // Utility: Clean JSON
    // ----------------------------
    public static String cleanJson(String response) {
        response = response.replaceAll('```json', '');
        response = response.replaceAll('```', '');
        response = response.replaceAll('\u00A0', ' ');
        return response.trim();
    }

    // ----------------------------
    // Get All Matches
    // ----------------------------
    @AuraEnabled(cacheable=true)
    public static List<Job_Match__c> getAllMatches(Id opportunityId) {
        return [
            SELECT Id, Match_Score__c, Explanation__c, Candidate_Name__r.Name
            FROM Job_Match__c
            WHERE Opportunity_Name__c = :opportunityId
            AND Match_Score__c >= 6
            ORDER BY CreatedDate DESC
 //ORDER BY Match_Score__c DESC NULLS LAST
        ];
    }

    // ----------------------------
    // Get Interview by Candidate
    // ----------------------------
    @AuraEnabled
    public static Interview__c getInterviewByCandidate(Id candidateId) {
        return [
            SELECT Id, Candidate_Name__r.Name, Interviewer_Name__c,
                   Scheduled_Date_Time__c, Opportunity__r.Name, Job_Description__c
            FROM Interview__c
            WHERE Candidate_Name__c = :candidateId
            LIMIT 1
        ];
    }

    // ----------------------------
    // Get Opportunity Details
    // ----------------------------
    @AuraEnabled(cacheable=true)
    public static Opportunity getOpportunityDetails(Id opportunityId) {
        return [
            SELECT Id, Job_Description__c, Skills_Required__c, Experience_Required__c
            FROM Opportunity
            WHERE Id = :opportunityId
            LIMIT 1
        ];
    }

    // ----------------------------
    // Create Interview (Map-based)
    // ----------------------------
    @AuraEnabled
    public static void createInterviewRecord(Map<String, Object> interviewData) {
        Interview__c interview = new Interview__c();
        interview.Candidate_Name__c = (Id)interviewData.get('Candidate_Name__c');
        interview.Interviewer_Name__c = (String)interviewData.get('Interviewer_Name__c');
        interview.Scheduled_Date_Time__c = (Datetime)interviewData.get('Scheduled_Date_Time__c');
        interview.Opportunity__c = (Id)interviewData.get('Opportunity__c');
        interview.Job_Description__c = (String)interviewData.get('Job_Description__c');
        insert interview;
    }

    // ----------------------------
    // Save Interview (field-based)
    // ----------------------------
    @AuraEnabled
    public static void saveInterview(String email, Id interviewerId, Datetime scheduledDateTime,
                                     Id candidateId, Id opportunityId, String jobDescription) {
        System.debug('✅ Entered saveInterview');
        try {
            if (String.isBlank(email)) throw new AuraHandledException('Email is required.');
            if (interviewerId == null) throw new AuraHandledException('Interviewer ID is required.');
            if (scheduledDateTime == null) throw new AuraHandledException('Scheduled date and time is required.');
            if (candidateId == null) throw new AuraHandledException('Candidate ID is required.');
            if (opportunityId == null) throw new AuraHandledException('Opportunity ID is required.');

            Interview__c interview = new Interview__c();
            interview.Interviewer_Name__c = interviewerId;
            interview.Scheduled_Date_Time__c = scheduledDateTime;
            interview.Candidate_Name__c = candidateId;
            interview.Opportunity__c = opportunityId;
            interview.Job_Description__c = jobDescription;

            insert interview;
            System.debug('✅ Interview inserted successfully: ' + interview.Id);

        } catch (Exception e) {
            UtilityClass.createElog(e, 'OpportunityMatchHelper', 'saveInterview');
            System.debug('❌ Error in saveInterview: ' + e.getMessage());
            throw new AuraHandledException('Failed to save interview: ' + e.getMessage());
        }
    }
} */