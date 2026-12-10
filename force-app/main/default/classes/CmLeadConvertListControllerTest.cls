@IsTest
private class CmLeadConvertListControllerTest {
    @IsTest
    static void opensCandidateMatchingWithTheTickedLeads() {
        List<Lead> leads = new List<Lead>{
            new Lead(LastName = 'Ravi', Company = 'Acme'),
            new Lead(LastName = 'Meena', Company = 'Globex')
        };
        insert leads;
        ApexPages.StandardSetController sc = new ApexPages.StandardSetController(leads);
        sc.setSelected(leads);
        Test.startTest();
        CmLeadConvertListController c = new CmLeadConvertListController(sc);
        String url = c.getTargetUrl();
        Test.stopTest();
        Assert.areEqual(2, c.getPickedCount());
        Assert.isTrue(url.startsWith('/lightning/n/Candidate_Matching?c__leads='), url);
        Assert.isTrue(url.contains(leads[0].Id) && url.contains(leads[1].Id), url);
    }

    @IsTest
    static void nothingTickedGivesNoUrl() {
        ApexPages.StandardSetController sc = new ApexPages.StandardSetController(new List<Lead>());
        CmLeadConvertListController c = new CmLeadConvertListController(sc);
        Assert.areEqual(0, c.getPickedCount());
        Assert.areEqual('', c.getTargetUrl());
        Assert.areEqual(0, c.getLeadIds().size());
    }
}
