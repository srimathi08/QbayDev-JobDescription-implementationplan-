@IsTest
private class ConnectReplyAddressTest {

    @IsTest
    static void replyAddressIsTheReplyServiceOrTheSender() {
        String addr = ConnectConversationService.replyToAddress();
        Integer services = [SELECT COUNT() FROM EmailServicesAddress
            WHERE IsActive = true AND Function.FunctionName = 'Candidate_Replies' AND Function.IsActive = true];
        if (services > 0) {
            System.assert(addr.startsWith('candidatereplies@') || addr.contains('@'), addr);
            System.assertNotEquals(UserInfo.getUserEmail(), addr);
        } else {
            System.assertEquals(UserInfo.getUserEmail(), addr);
        }
    }
}