/**
 * 16-12-2026: friendly replies to casual messages in Magic Search ("good morning", "how are you", "thanks", "bye" ...).
 * Rules only - no AI call. DataAskService.plan() uses it when every word of the message is a small-talk word.
 * The reply answers each thing the person said (up to three), in order, and ends with a search tip when it fits.
 */
public with sharing class MagicSearchChat {

    private static final Set<String> HELLO = new Set<String>{
        'hello', 'hi', 'hii', 'hiii', 'hey', 'hai', 'helo', 'hallo', 'hiya', 'yo', 'greetings', 'namaste', 'vanakkam'
    };
    private static final Set<String> THANKS = new Set<String>{ 'thanks', 'thank', 'thx', 'thnx', 'tq', 'ty' };
    private static final Set<String> BYE = new Set<String>{ 'bye', 'byee', 'goodbye', 'cya', 'tata' };
    private static final Set<String> PRAISE = new Set<String>{
        'great', 'nice', 'cool', 'awesome', 'super', 'wow', 'love', 'superb', 'amazing', 'excellent', 'smart', 'brilliant'
    };
    private static final Set<String> OKAY = new Set<String>{ 'ok', 'okay', 'k', 'fine', 'alright', 'yes', 'no', 'hmm', 'sure' };
    private static final Set<String> LAUGH = new Set<String>{ 'lol', 'haha', 'hehe', 'funny' };
    private static final Map<String, String> FESTIVALS = new Map<String, String>{
        'pongal' => 'Happy Pongal', 'diwali' => 'Happy Diwali', 'christmas' => 'Merry Christmas',
        'year' => 'Happy New Year', 'birthday' => 'Happy birthday', 'weekend' => 'Have a lovely weekend'
    };

    /** Every word the replies understand (DataAskService.isSmallTalk adds its own linking words). */
    public static final Set<String> WORDS = new Set<String>{
        'good', 'gud', 'gm', 'gn', 'morning', 'mrng', 'morng', 'afternoon', 'noon', 'evening', 'evng', 'night', 'day',
        'how', 'are', 'is', 'am', 'you', 'u', 'r', 'ya', 'doing', 'it', 'going', 'what', 'whats', 's', 'up', 'sup', 'wassup',
        'see', 'later', 'take', 'care', 'test', 'testing', 'please', 'there', 'can', 'could', 'do', 'help', 'me', 'your',
        'name', 'who', 'i', 'im', 'and', 'so', 'much', 'very', 'the', 'a', 'to', 'for', 'of', 'too', 'same', 'again',
        'magic', 'search', 'assistant', 'bot', 'qbay', 'dear', 'sir', 'madam', 'friend', 'all', 'everyone', 'team', 'bro',
        'buddy', 'well', 'done', 'job', 'sorry', 'welcome', 'happy', 'new', 'tell', 'joke', 'features', 'abilities',
        'pongal', 'diwali', 'christmas', 'year', 'birthday', 'weekend', 'wish', 'wishes', 'many', 'returns', 'nice', 'meet'
    };
    static {
        for (Set<String> s : new List<Set<String>>{ HELLO, THANKS, BYE, PRAISE, OKAY, LAUGH }) WORDS.addAll(s);
    }

    private static final String SEARCH_TIP = 'What shall we find today? Try "Salesforce developer Chennai 5+ years", '
        + '"opportunities created last week" or "fields of Job Description" ✨';

    @TestVisible static Integer hourOverride;

    /** The reply to a casual message. */
    public static String reply(String message) {
        List<String> w = new List<String>();
        for (String x : message.toLowerCase().split('[^a-z0-9]+')) if (String.isNotBlank(x)) w.add(x);
        Set<String> s = new Set<String>(w);
        String q = ' ' + String.join(w, ' ') + ' ';
        String name = String.isBlank(UserInfo.getFirstName()) ? '' : ', ' + UserInfo.getFirstName();

        List<String> parts = new List<String>();
        Boolean tip = false;

        // 1. greetings: say the same greeting back; a plain "hi" gets the greeting for the time of day
        if (s.contains('morning') || s.contains('mrng') || s.contains('morng') || s.contains('gm')) {
            parts.add('Good morning' + name + '! ☀️ Wishing you a fresh and productive day.');
            tip = true;
        } else if (s.contains('afternoon') || s.contains('noon')) {
            parts.add('Good afternoon' + name + '! 🌤️ Hope your day is going smoothly.');
            tip = true;
        } else if (s.contains('evening') || s.contains('evng')) {
            parts.add('Good evening' + name + '! 🌇 Hope you had a great day.');
            tip = true;
        } else if (s.contains('night') || s.contains('gn')) {
            parts.add('Good night' + name + '! 🌙 Rest well, see you tomorrow.');
        } else if (anyOf(s, HELLO) || q.contains(' nice to meet ')) {
            parts.add(timeGreeting() + name + '! 👋 So nice to see you here.');
            tip = true;
        }
        for (String f : FESTIVALS.keySet()) {
            if (s.contains(f)) {
                parts.add(FESTIVALS.get(f) + name + '! 🎉 Thank you for the wishes, same to you.');
                break;
            }
        }

        // 2. what they asked or said
        if (q.contains(' how are you ') || q.contains(' how r u ') || q.contains(' how are u ') || q.contains(' how is it going ')
                || q.contains(' how do you do ') || q.contains(' how you doing ')) {
            parts.add('I am doing great, thanks for asking! 😊 Hope you are doing well too.');
        } else if (s.contains('sup') || s.contains('wassup') || q.contains(' whats up ') || q.contains(' what s up ')) {
            parts.add('All good here, ready to search for you! 🚀');
        }
        if (q.contains(' who are you ') || q.contains(' your name ') || q.contains(' who r u ')) {
            parts.add('I am Magic Search 🔮, your Qbay assistant. I find people by skills and answer questions about your records and org setup.');
            tip = true;
        } else if (s.contains('help') || s.contains('features') || s.contains('abilities') || q.contains(' what can you do ')) {
            parts.add('Happy to help! 🤝 I can find candidates, employees and contractors by skills and experience, '
                + 'answer questions about your records (leads, accounts, opportunities, jobs) and explain the org setup '
                + '(fields, picklists, record types, reports).');
            tip = true;
        }
        if (anyOf(s, THANKS)) parts.add('You are most welcome! 🙌 Happy to help anytime.');
        if (s.contains('sorry')) parts.add('No worries at all! 😊');
        if (s.contains('joke')) {
            parts.add('Why did the candidate bring a ladder to the interview? Because they heard the job was on the next level! 😄');
        } else if (anyOf(s, LAUGH)) {
            parts.add('Glad that made you smile! 😄');
        }
        if (anyOf(s, PRAISE) || q.contains(' well done ') || q.contains(' good job ')) {
            parts.add('Thank you, that made my day! 😄');
        }
        if (s.contains('test') || s.contains('testing')) parts.add('I am here and working fine! ✅');
        if (anyOf(s, BYE) || q.contains(' see you ') || q.contains(' take care ')) {
            parts.add('Bye' + name + '! 👋 Have a wonderful day.');
            tip = false;
        }
        if (parts.isEmpty() && anyOf(s, OKAY)) parts.add('Okay! 👍');
        if (parts.isEmpty()) {
            parts.add('Hi' + name + '! 👋');
            tip = true;
        }

        while (parts.size() > 3) parts.remove(parts.size() - 1);
        if (tip) parts.add(SEARCH_TIP);
        return String.join(parts, ' ');
    }

    private static Boolean anyOf(Set<String> words, Set<String> wanted) {
        for (String w : wanted) if (words.contains(w)) return true;
        return false;
    }

    private static String timeGreeting() {
        Integer h = hourOverride != null ? hourOverride : Datetime.now().hour(); // the user's own time zone
        if (h >= 5 && h < 12) return 'Good morning';
        if (h >= 12 && h < 17) return 'Good afternoon';
        if (h >= 17 && h < 22) return 'Good evening';
        return 'Hello';
    }
}
