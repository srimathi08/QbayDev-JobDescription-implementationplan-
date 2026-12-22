trigger ChatterFeedItemTrigger on FeedItem (after insert) {
    ChatterEmailBridge.onAfterInsert(Trigger.new);
}