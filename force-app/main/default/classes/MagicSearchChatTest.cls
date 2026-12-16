@IsTest
private class MagicSearchChatTest {

    static String chat(String q) {
        DataAskService.RoutePlan r = DataAskService.plan(q);
        Assert.areEqual('chat', r.kind, q);
        return r.understood;
    }

    @IsTest
    static void greetingsAreAnsweredInKind() {
        Assert.isTrue(chat('good morning').startsWith('Good morning'), chat('good morning'));
        Assert.isTrue(chat('Good afternoon team').startsWith('Good afternoon'));
        Assert.isTrue(chat('good evening').startsWith('Good evening'));
        Assert.isTrue(chat('good night').startsWith('Good night'));
        Assert.isTrue(chat('gm').startsWith('Good morning'));
        Assert.isTrue(chat('good morning').contains('What shall we find today?'));
        Assert.isFalse(chat('good night').contains('What shall we find today?'));

        // a plain hello gets the greeting for the user's time of day
        MagicSearchChat.hourOverride = 9;
        Assert.isTrue(chat('hi').startsWith('Good morning'));
        MagicSearchChat.hourOverride = 14;
        Assert.isTrue(chat('hello').startsWith('Good afternoon'));
        MagicSearchChat.hourOverride = 19;
        Assert.isTrue(chat('hey there').startsWith('Good evening'));
        MagicSearchChat.hourOverride = 23;
        Assert.isTrue(chat('vanakkam').startsWith('Hello'));
    }

    @IsTest
    static void casualMessagesGetFriendlyReplies() {
        String r = chat('hello hi how are you');
        Assert.isTrue(r.contains('I am doing great'), r);
        Assert.isTrue(chat('whats up').contains('ready to search'));
        Assert.isTrue(chat('who are you').contains('I am Magic Search'));
        Assert.isTrue(chat('what is your name').contains('I am Magic Search'));
        Assert.isTrue(chat('can you help me').contains('Happy to help'));
        Assert.isTrue(chat('thank you so much').contains('most welcome'));
        Assert.isTrue(chat('sorry').contains('No worries'));
        Assert.isTrue(chat('tell me a joke').contains('ladder'));
        Assert.isTrue(chat('haha').contains('smile'));
        Assert.isTrue(chat('awesome, good job').contains('made my day'));
        Assert.isTrue(chat('test').contains('working fine'));
        Assert.isTrue(chat('ok').startsWith('Okay'));
        Assert.isTrue(chat('happy pongal').contains('Happy Pongal'));
        r = chat('thanks, bye');
        Assert.isTrue(r.contains('most welcome') && r.contains('Bye'), r);
        Assert.isFalse(r.contains('What shall we find today?'), r);
        Assert.isTrue(chat('please').startsWith('Hi'));
        // at most three answers plus the tip
        r = chat('hi how are you who are you thanks sorry');
        Assert.isFalse(r.contains('No worries'), r);
    }

    @IsTest
    static void searchesAreNotChat() {
        Assert.areEqual('people', DataAskService.plan('good morning, find Java developers').kind);
        Assert.areEqual('data', DataAskService.plan('thanks, how many opportunities were created last week?').kind);
    }
}
