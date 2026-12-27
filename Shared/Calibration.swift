import CoreGraphics
import CryptoKit
import Foundation

#if canImport(UIKit)
  import UIKit
#endif

enum TypingLayout: String, Codable, CaseIterable {
  case outerPortrait, outerLandscape, innerPortrait, innerLandscape

  var label: String {
    switch self {
    case .outerPortrait: return "Portrait"
    case .outerLandscape: return "Landscape"
    case .innerPortrait: return "Inside · Portrait"
    case .innerLandscape: return "Inside · Landscape"
    }
  }

  // Classify the display, never the keyboard's much shorter window. The
  // two landscape and portrait layouts can have nearly identical widths.
  static func detect(screen: CGSize, landscape: Bool) -> Self? {
    guard screen.width > 0, screen.height > 0 else { return nil }
    if min(screen.width, screen.height) < 600 {
      return landscape ? .outerLandscape : .outerPortrait
    }
    return landscape ? .innerLandscape : .innerPortrait
  }
  #if canImport(UIKit)
    @MainActor static func current(in view: UIView) -> Self? {
      guard let scene = view.window?.windowScene else { return nil }
      let size = scene.screen.bounds.size
      let orientation = scene.effectiveGeometry.interfaceOrientation
      return detect(
        screen: size,
        landscape: orientation == .unknown ? size.width > size.height : orientation.isLandscape)
    }
  #endif
}

extension Preferences {
  func patterns(for layout: TypingLayout?) -> [String]? {
    guard let layout else { return nil }
    if let layoutBias { return layoutBias[layout.rawValue] }
    return layout == .outerPortrait ? keyBias : nil
  }
  mutating func setPatterns(_ patterns: [String]?, for layout: TypingLayout) {
    if layoutBias == nil {
      layoutBias = [:]
      layoutBias?[TypingLayout.outerPortrait.rawValue] = keyBias
      keyBias = nil
    }
    layoutBias?[layout.rawValue] = patterns
  }
}

enum PracticeMode: String, Codable, CaseIterable {
  case type = "Type"
  case speak = "Speak"
}

// IDs are stable across builds. The original ten prompts remain available
// for old results. Only the test UI and scorer use this bank.
struct PracticeDeck: Codable, Equatable {
  let ids: [Int]
  private static let alternatives: [[String]] = [
    [
      "Robin just called me back.",
      "Robin found the spare key.",
      "Robin is already outside.",
      "Robin sent a photo earlier.",
      "Robin wants to come along.",
      "Robin will be home soon.",
    ],
    [
      "Is your phone still charging?",
      "Could we do dinner tomorrow?",
      "Are you back in town yet?",
      "What time does the show start?",
      "Did the package arrive today?",
      "Can we move our meeting up?",
    ],
    [
      "I checked again and it works now.",
      "I think we can make it by noon.",
      "I looked it up and you were right.",
      "I sent it over a few minutes ago.",
      "I tried it twice and got the same thing.",
      "I can see the change on my phone.",
    ],
    [
      "Please save a seat for me tonight.",
      "Please leave the box by the door.",
      "Please send the address again.",
      "Please bring the bags inside.",
      "Please pick a place for lunch.",
      "Please put the keys on the table.",
    ],
    [
      "We can walk but it might rain later.",
      "I can drive if you need a ride.",
      "It looks good but the price went up.",
      "We had a plan but the weather changed.",
      "I was going to call but it got late.",
      "We could stop on the way back home.",
    ],
    [
      "The blue jacket is next to the zipper bag.",
      "That box is just the right size for it.",
      "The quiz was much easier than I expected.",
      "Just grab a few extra slices of pizza.",
      "We have to fix the lock before we leave.",
      "My flight was delayed by almost an hour.",
    ],
    [
      "Actually, Friday works better for me.",
      "By the way, the train is running late.",
      "After lunch, we can go for a walk.",
      "Thanks, I already have a copy of that.",
      "If you have time, give me a call.",
      "Before you leave, check the back door.",
    ],
    [
      "Can you meet me in twenty minutes?",
      "Will you be here before eight?",
      "Should we leave around half past ten?",
      "Does Thursday afternoon still work?",
      "Do you have five minutes to talk?",
      "Could you be ready in an hour?",
    ],
    [
      "There is a little more work to do.",
      "We need a better way to keep track.",
      "My next meeting is across town.",
      "The front gate should be open now.",
      "Our friends are coming over later.",
      "The store closes early on Sunday.",
    ],
    [
      "Text me when you get a chance.",
      "Let me check and get back to you.",
      "Send me the link when you can.",
      "Give me a minute to find it.",
      "Meet me outside the main entrance.",
      "Remind me to bring it tomorrow.",
    ],
    // Keep one long word per short message. Vary its position so Speak
    // tests the start and end of recordings as well as continuous speech.
    [
      "I almost missed my appointment.",
      "The receipt was unnecessary.",
      "We left immediately.",
      "Did you get the attachment?",
      "I packed a toothbrush.",
      "That was embarrassing.",
      "Maintenance starts tomorrow.",
      "Check the refrigerator.",
      "I accidentally called you.",
      "Can we reschedule lunch?",
      "The temperature just dropped.",
      "Apparently we got the last two.",
    ],
    [
      "I filled out the questionnaire.",
      "We can travel independently.",
      "The investigation took a week.",
      "Congratulations on the new job!",
      "I need a recommendation.",
      "The new configuration works.",
      "We have a misunderstanding.",
      "Is transportation included?",
      "Accessibility matters here.",
      "I saved the documentation.",
      "The weather is unpredictable.",
      "Who handles reimbursement?",
    ],
  ] + messages.map { group in group.map { $0.0 } }
    + messages.map { group in group.map { $0.0 + " " + $0.1 } }

  // Groups 12–15 retain the first sentences for saved build 22 scores.
  // Groups 16–19 use the same version numbers for the full messages.
  private static let messages: [[(String, String)]] = [
    // Runs of short function words and contractions.
    [
      (
        "It is in my bag.",
        "Check the small zip pocket on the side by the strap."
      ),
      (
        "I can do it if you can.",
        "Let's split the work and meet up at my place after lunch."
      ),
      (
        "We ran out of it.",
        "Can you pick some up on your way back from the store?"
      ),
      (
        "Let me in when you get up.",
        "I left my key on the desk and the side door is locked."
      ),
      (
        "I'm on my way to you.",
        "I'll call when I get off the bus so you can let me in."
      ),
      (
        "Put it on top of the box.",
        "That way I can see it as soon as I walk in the door."
      ),
      (
        "I'll be by at six.",
        "If the gate is shut, just leave the key under the mat."
      ),
      (
        "I had to go back in.",
        "I got as far as the car before I saw I had the wrong bag."
      ),
      (
        "She is up for it too.",
        "We can stop by her house and take just one car from there."
      ),
      (
        "He got it for us.",
        "Do you know how much we owe him for the parts and the trip?"
      ),
      (
        "I used to think so too.",
        "Then I gave it a shot and it took less time than I thought."
      ),
      (
        "It's up to you now.",
        "I've sent both dates to the group so just pick one that fits."
      ),
      (
        "A bit of it fell off.",
        "I found the loose piece on the floor next to the couch."
      ),
      (
        "You can count me in.",
        "Let me know what I can bring and how many of us will be there."
      ),
      (
        "We did it on our own.",
        "It took a few tries to get the legs on the right way round."
      ),
      (
        "If it is wet, let it dry.",
        "We can put it back in the shed once the sun goes down."
      ),
      (
        "I was just about to ask.",
        "Do you know if they still have room for one more at the table?"
      ),
      (
        "We may be a bit late.",
        "The car is packed but we still need to stop for gas on the way."
      ),
      (
        "I'm not sure it is.",
        "Can you read me the last line on the back of the box again?"
      ),
      (
        "I sent it to him.",
        "He said he would take a look and get back to us by the end of the day."
      ),
      (
        "They had it in stock.",
        "I got the last one on the shelf and they held it for me until noon."
      ),
      (
        "I'd go if I were you.",
        "You can always get a ride back with me if you want to leave early."
      ),
      (
        "It was so hot in there.",
        "We had to step out for a bit and get some air before the next set."
      ),
      (
        "I have one of my own.",
        "You can keep the one I lent you until you're done with the job."
      ),
      (
        "It's as good as new.",
        "All it took was a new seal and a bit of oil on the hinge."
      ),
      (
        "She can go with me.",
        "I'll drop her off at the front door so she can get a seat for us."
      ),
      (
        "I'll see you in a few.",
        "I'm just down the road and I can see your lights from here."
      ),
      (
        "I'm all for it.",
        "How about we try it for a week and see if it saves us any time?"
      ),
      (
        "We are out of milk.",
        "I'll add it to the list in case you get to the shop before I do."
      ),
      (
        "Try to be here by ten.",
        "It takes a while to sign in and the tour starts right on time."
      ),
      (
        "It has to be one of us.",
        "We need to pick a driver before we all head out for the night."
      ),
      (
        "It took me a day or so.",
        "Most of that time went into the last bit of work on the door."
      ),
    ],
    // Easily confused words in context.
    [
      (
        "Turn it off on the way out.",
        "The switch is on the left just past the coat rack by the stairs."
      ),
      (
        "I saw what was in the cart.",
        "Do we really need two bags of rice and a whole case of soap?"
      ),
      (
        "My cat hid by the car.",
        "I had to crawl down on my knees to get her out from under it."
      ),
      (
        "We can go now or wait.",
        "If we leave in ten minutes we can still beat the rush home."
      ),
      (
        "I got your note at work.",
        "I had to wait for a break to sit down and read it all the way through."
      ),
      (
        "We got on the bus just in time.",
        "The doors shut as soon as we found two seats at the back."
      ),
      (
        "He put his hat on my bag.",
        "I left it there so he would see it when he came back for his keys."
      ),
      (
        "Our dog got out last night.",
        "We found him asleep on the front step when we went to look for him."
      ),
      (
        "I left my coat on the boat.",
        "Can you ask the crew to put it in a dry spot until we get back?"
      ),
      (
        "Get the red cup off the rug.",
        "Put it in the sink and wipe up the spill before it has time to set."
      ),
      (
        "I read the rest in bed.",
        "The end was so good I had to go back and read the first page again."
      ),
      (
        "She said we should stay.",
        "It looks like the worst of the storm will pass in an hour or so."
      ),
      (
        "We won by one point.",
        "I was sure the last shot was going to roll off the rim and fall out."
      ),
      (
        "I need a new pair of shoes.",
        "The left one leaks every time I step in a puddle on my way to work."
      ),
      (
        "I know we have no ice.",
        "I just put a fresh tray in so we should be all set by dinner."
      ),
      (
        "The keys are near the door.",
        "Look in the blue bowl on the low shelf where we keep the mail."
      ),
      (
        "You can use my pen for now.",
        "Just put it back in the top drawer when you are done with it."
      ),
      (
        "I paid for two of them.",
        "The sale only took a bit off the first one so I kept the receipt."
      ),
      (
        "I'll take the next train.",
        "The one I wanted got in late and went right past my stop."
      ),
      (
        "I put the pot on low.",
        "Give it a stir in a few minutes so the beans don't stick to the base."
      ),
      (
        "We went west at the fork.",
        "The sign by the old mill said the other path was closed for the day."
      ),
      (
        "The map says to turn right.",
        "I think we went one block too far when we came out of the lot."
      ),
      (
        "Send the file to my team.",
        "They need to see the new figures before we get on the call at noon."
      ),
      (
        "It was too far to walk.",
        "We took a cab there and caught the last bus home after the show."
      ),
      (
        "Pick up a can of soup.",
        "I have the rest of what we need for a quick meal when you get in."
      ),
      (
        "The lid is on the pan.",
        "Tilt it a bit so the steam can get out and it won't boil over."
      ),
      (
        "I meant to say yes.",
        "I read your text too fast and thought you meant next week instead."
      ),
      (
        "This word looks wrong to me.",
        "Can you check the way I wrote it in the note I sent you last night?"
      ),
      (
        "I need it by noon today.",
        "If you can send me a rough draft now I can fill in the rest myself."
      ),
      (
        "Try it in a few words.",
        "I want to see if the whole thing will fit on one line on my phone."
      ),
      (
        "I can't find my card.",
        "I think I left it on the counter when I went to pay for the fuel."
      ),
      (
        "I lost the last game.",
        "I was up by three with a minute left and then I missed two easy shots."
      ),
    ],
    // Short questions.
    [
      (
        "Is it worth it to go?",
        "We have to drive an hour each way and we can only stay until five."
      ),
      (
        "Do you want me to call?",
        "I can talk now if you're free or I can try again on the way home."
      ),
      (
        "Are we on for lunch?",
        "I have a table for two at the new place just down the street from you."
      ),
      (
        "Can I get a ride home?",
        "I had to leave my bike at the shop and the bus is running late."
      ),
      (
        "Did he say when or where?",
        "I know we're meant to meet up but I don't have a time or a place yet."
      ),
      (
        "Will you be in town soon?",
        "I'll be at the office all day if you want to stop in and say hi."
      ),
      (
        "Is this one yours or mine?",
        "I found it in the bag we took to the gym and the tags look the same."
      ),
      (
        "How far is it from here?",
        "If it's under a mile I'd like to walk and leave the car where it is."
      ),
      (
        "Why is the fan still on?",
        "I set it to run for an hour when I got up and that was ages ago."
      ),
      (
        "Who has the spare key?",
        "I need to get in for a minute to grab a few things from the hall."
      ),
      (
        "What did I miss?",
        "My call ran over and I got here just as you were about to wrap up."
      ),
      (
        "Can we fit it in the van?",
        "We can fold the back seats down and put the bags up front with us."
      ),
      (
        "Did you lock up yet?",
        "I have to go back for my phone and I left my keys on the desk too."
      ),
      (
        "Is it too late to join?",
        "I just saw your note and I could be there in about ten minutes."
      ),
      (
        "Do we need more time?",
        "I can move the next call back a bit if we still have a lot to cover."
      ),
      (
        "Are you free at half past five?",
        "I could swing by on my way to the game and give you a lift."
      ),
      (
        "Can she come with us?",
        "I can make room in the back if we move the bags to the trunk."
      ),
      (
        "How do I get back to it?",
        "I closed the tab by mistake and now I can't find the link in my mail."
      ),
      (
        "Was that a yes or a no?",
        "The sound cut out right as you gave me your answer on the call."
      ),
      (
        "Should I pay you now?",
        "I have cash with me or I can send it once I get back to my desk."
      ),
      (
        "Did the rain stop yet?",
        "I'd like to take the dog out for a walk while the path is still clear."
      ),
      (
        "Is my hat in your car?",
        "I had it on when we left the house but it was gone by the time we got in."
      ),
      (
        "Do you see what I mean?",
        "The last few words get cut off when I turn the screen on its side."
      ),
      (
        "Are they here to pick us up?",
        "I see a white van out front but I can't read the name on the side."
      ),
      (
        "Can you hear me now?",
        "I took the phone off mute and moved to a quiet spot down the hall."
      ),
      (
        "Where did you put the mail?",
        "I'm looking for a small brown box with my name on the top of it."
      ),
      (
        "How much do I owe you?",
        "I had the fish and a cup of tea and we split a piece of cake at the end."
      ),
      (
        "Is the shop open on Sunday?",
        "It would save us a trip if we could drop it off on the way to the park."
      ),
      (
        "Did we run out of gas?",
        "The grill went out just as I was about to put the rest of the food on."
      ),
      (
        "Does it work on the web?",
        "I'd like to try it on my laptop before I put the app on my phone."
      ),
      (
        "What if we go a day early?",
        "We could get a good spot by the lake and set up camp while it's light."
      ),
      (
        "Will that be enough for both of us?",
        "I can cook a bit more rice if you think we'll need it later."
      ),
    ],
    // Everyday actions and concrete nouns.
    [
      (
        "Tap the link in my text.",
        "It should take you right to the page where you can pick a time for us."
      ),
      (
        "Plug it in at the wall.",
        "The strip under the desk is off so it won't get any power down there."
      ),
      (
        "Set a timer for ten minutes.",
        "When it goes off, flip the tray around and check the color on top."
      ),
      (
        "The app froze on my phone.",
        "I had to quit and open it again to see the last line of your note."
      ),
      (
        "I hit send too soon.",
        "Give me a minute to add the file and I'll send it again with the link."
      ),
      (
        "Save a copy of the draft.",
        "I want to try a new title but I may go back to the one we had last week."
      ),
      (
        "I need to fix a bug.",
        "It only shows up when I type a word and hit the space bar twice in a row."
      ),
      (
        "The code is in the last email.",
        "It's near the end of the note just above the line with my name on it."
      ),
      (
        "Add the date to the list.",
        "That way we can see who is free and how much time we have left to plan."
      ),
      (
        "I'll drop a pin on the map.",
        "Take the side road by the farm and keep going until you see a red barn."
      ),
      (
        "I put a lamp on my desk.",
        "Now I can read at night without having to turn on the big light in here."
      ),
      (
        "Move the chair to the left.",
        "I need a bit more space to get past it when I come in with the bags."
      ),
      (
        "The sink is full of cups.",
        "Can you wash them while I clear the rest of the plates off the table?"
      ),
      (
        "We need eggs and a loaf of bread.",
        "I think we still have some jam left in the back of the fridge."
      ),
      (
        "Cut the lime in half.",
        "Use one side for the sauce and save the rest for the drinks at the end."
      ),
      (
        "I made tea for both of us.",
        "Yours is in the green mug by the window with a bit of milk in it."
      ),
      (
        "Keep the soup hot for me.",
        "I should be home by eight if the next train gets here on time."
      ),
      (
        "The rice is done now.",
        "Let it sit for a few minutes while I cut up the fish and set the table."
      ),
      (
        "Give the dog a bath.",
        "He ran through the mud on the way home and now it's all over the floor."
      ),
      (
        "Feed the fish when you get up.",
        "Just a pinch will do since I gave them a bit more than usual last night."
      ),
      (
        "I took the kids to the park.",
        "We got there in time to see the ducks come out of the reeds for some food."
      ),
      (
        "Grab a hat and some sun cream.",
        "There is hardly any shade on the walk from the car to the beach."
      ),
      (
        "I rode my bike up the hill.",
        "The ride back down was so fast that I had to slow down for the last turn."
      ),
      (
        "Meet us at the end of the trail.",
        "We'll wait by the sign with the map just past the foot of the bridge."
      ),
      (
        "We saw a deer by the lake.",
        "It stood still for a bit and then ran back into the trees as we got close."
      ),
      (
        "The wind blew the gate shut.",
        "I had to pull it open with both hands to let the dog back into the yard."
      ),
      (
        "I hung the wet towel up to dry.",
        "Can you bring it in before it gets dark in case it starts to rain?"
      ),
      (
        "I put air in the tire.",
        "It felt fine on the way home but I want to check it again in the morning."
      ),
      (
        "The bill is due next week.",
        "I'll pay it now so we can cross it off the list before we go out of town."
      ),
      (
        "I have a cold and a bad cough.",
        "I think I'll stay home today and try to get some rest while it's quiet."
      ),
      (
        "Let's eat out for a change.",
        "I know a good place where we can sit in the sun and watch the boats go by."
      ),
      (
        "I'll book a room for us.",
        "Do you want a view of the sea or would you like to be near the pool?"
      ),
    ],
  ]
  private static let names = [
    "I saw Robin on Monday.",
    "Call Robin on the way home.",
    "Ask Robin on Thursday.",
    "I met Robin on the train.",
    "Text Robin on your way over.",
    "We can visit Robin on Sunday.",
  ]
  private static let paragraphs = [
    ("send the link", "thanks"),
    ("we are outside", "take your time"),
    ("the order is ready", "see you soon"),
    ("I found the keys", "thanks for checking"),
    ("please call me", "talk soon"),
    ("lunch is ready", "come on over"),
  ]

  // Balance short and long prompts across the training and held-out halves
  // and the alternating Speak packet sizes.
  static func draw(_ mode: PracticeMode, avoiding recent: [Int]) -> Self {
    func pick(_ group: Int) -> Int {
      let options = alternatives[group].indices.map { group * 100 + $0 }
      var available = Set(options)
      for used in recent where available.count > 1 {
        // Avoid recently practiced opening sentences after an upgrade.
        available.remove((1200..<1600).contains(used) ? used + 400 : used)
      }
      return available.randomElement()!
    }
    let required = mode == .speak ? [1, 2, 6] : [0, 6]
    let others = (0..<10).filter { !required.contains($0) }.shuffled()
    var everyday = (required + others.prefix(4 - required.count)).map(pick).shuffled()
    var passages = (16...19).map(pick).shuffled()
    var long = [pick(10), pick(11)].shuffled()
    let first = Int.random(in: 0..<5)
    let second = (5..<10).filter { $0 % 2 != first % 2 }.randomElement()!
    var ids = [Int]()
    for (half, longSlot) in [(0..<5, first), (5..<10, second)] {
      let remaining = half.filter { $0 != longSlot }
      let even = remaining.filter { $0.isMultiple(of: 2) }.randomElement()!
      let odd = remaining.filter { !$0.isMultiple(of: 2) }.randomElement()!
      for slot in half {
        if slot == longSlot {
          ids.append(long.removeLast())
        } else if slot == even || slot == odd {
          ids.append(passages.removeLast())
        } else {
          ids.append(everyday.removeLast())
        }
      }
    }
    return Self(ids: ids)
  }
  static func cue(_ id: Int, mode: PracticeMode) -> (prompt: String, target: String)? {
    let group = id / 100
    let version = id % 100
    guard alternatives.indices.contains(group), alternatives[group].indices.contains(version)
    else { return nil }
    if mode == .speak {
      if group == 1 { return (names[version], names[version]) }
      if group == 2 {
        let (a, b) = paragraphs[version]
        func capitalized(_ text: String) -> String {
          text.prefix(1).uppercased() + text.dropFirst()
        }
        return (
          "Um, \(a) period new paragraph new paragraph \(b).",
          "\(capitalized(a)).\n\n\(capitalized(b))."
        )
      }
    }
    let text = alternatives[group][version]
    return (text, mode == .speak ? SpokenNumbers.apply(text) : text)
  }
}

struct PracticeRound: Identifiable, Codable, Equatable {
  static let requestKey = "practice.request.v1"
  static let replyKey = "practice.reply.v1"
  static let speechReadyKey = "practice.speech-ready.v1"
  static let connectedKey = "practice.connected.v1"
  static let tryConnectedKey = "try.connected.v1"
  static var tryPrefix: String { AppIdentity.base + ".try." }
  static let historyKey = "practice.scores.v1"
  static var prefix: String { AppIdentity.base + ".practice." }
  static let prompts = [
    "Robin is on her way home.",
    "Is the keyboard working right now?",
    "I just tested it and it looks good.",
    "Please pick up coffee on Friday.",
    "I can come by but the car is charging.",
    "The quick brown fox jumps over a lazy dog.",
    "For instance, the meeting starts at three.",
    "Can you call me in fifteen minutes?",
    "I need a little more time to get ready.",
    "Let me know when you get there.",
  ]
  let id: UUID
  let mode: PracticeMode
  let index: Int
  let expires: Date
  let runID: UUID?
  let deck: PracticeDeck?
  // The app sets this *before* dismissing the field to score it. An earlier
  // disappearance (e.g. switching keyboards) cannot count as a full trace.
  var checking: Bool?
  var tapTraining: [String: [String: TapOffset]]?
  init(
    _ mode: PracticeMode, _ index: Int, now: Date = Date(), runID: UUID? = nil,
    deck: PracticeDeck? = nil
  ) {
    id = UUID()
    self.runID = runID
    self.deck = deck
    self.mode = mode
    self.index = index
    expires = now.addingTimeInterval(300)
  }
  // Speak the cue verbatim. Score the intended output after cleanup.
  static func prompt(_ mode: PracticeMode, _ index: Int) -> String {
    if mode == .speak {
      if index == 1 { return "Call Robin on Friday." }
      if index == 2 { return "Um, please bring coffee period new paragraph new paragraph thanks." }
    }
    return Self.prompts[index]
  }
  var promptID: Int? {
    guard let deck, deck.ids.indices.contains(index) else { return nil }
    return deck.ids[index]
  }
  private var cue: (prompt: String, target: String)? {
    promptID.flatMap { PracticeDeck.cue($0, mode: mode) }
  }
  var prompt: String { cue?.prompt ?? Self.prompt(mode, index) }
  var target: String {
    if let cue { return cue.target }
    if mode == .speak && index == 2 { return "Please bring coffee.\n\nThanks." }
    return mode == .speak ? SpokenNumbers.apply(prompt) : prompt
  }
  var marker: String { Self.prefix + id.uuidString }
  // Alternate within each shuffled Speak run, randomizing which size goes
  // first. Resuming a round preserves the assignment.
  var shortSpeechPackets: Bool {
    guard mode == .speak, let runID, checking != true, active() else { return false }
    return index % 2 == Int(runID.uuid.0 % 2)
  }
  var isLast: Bool { index == Self.prompts.count - 1 }
  var action: String { isLast ? "Finish" : "Next" }
  func next(now: Date = Date()) -> Self? {
    guard let runID, !isLast else { return nil }
    return Self(mode, index + 1, now: now, runID: runID, deck: deck)
  }
  func renewed() -> Self {
    Self(mode, index, runID: runID, deck: deck)
  }
  func canAutoSubmit(_ ready: UUID?) -> Bool {
    mode == .speak && runID != nil && checking != true && ready == id && active()
  }
  func submission(_ response: String) -> String? {
    let value = mode == .type && response.hasSuffix("\n") ? String(response.dropLast()) : response
    return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
  }
  func active(now: Date = Date()) -> Bool {
    Self.prompts.indices.contains(index) && (deck == nil || cue != nil) && expires > now
      && expires.timeIntervalSince(now) <= 300
  }
  func accepts(_ marker: String?, now: Date = Date()) -> Bool {
    marker == self.marker && active(now: now)
  }
}

// Align characters so one missed key doesn't shift every later comparison.
// Only isolated alphabet keys, space and a gap can occur in the confusion counts.
struct PracticeDiff: Codable, Equatable {
  var units = 0
  var errors = 0
  var missed = 0
  var extra = 0
  var pairs: [String: Int] = [:]

  static func typing(_ expected: String, _ actual: String) -> PracticeDiff {
    func content(_ text: String) -> String {
      String(text.prefix(256).filter { !$0.isPunctuation }).trimmingCharacters(
        in: .whitespacesAndNewlines)
    }
    var result = PracticeDiff(content(expected), content(actual), mode: .type)
    result.pairs = [:]
    return result
  }
  init(_ expected: String, _ actual: String, mode: PracticeMode) {
    if mode == .speak {
      let words = FeedbackMeter.tokens(expected)
      units = words.count
      errors = FeedbackMeter.distance(words, FeedbackMeter.tokens(String(actual.prefix(256))))
      return
    }
    let a = Array(expected.lowercased())
    let b = Array(actual.prefix(256).lowercased())
    units = a.count
    var d = Array(repeating: Array(0...b.count), count: a.count + 1)
    for i in a.indices {
      d[i + 1][0] = i + 1
      for j in b.indices {
        d[i + 1][j + 1] = min(d[i][j + 1] + 1, d[i + 1][j] + 1, d[i][j] + (a[i] == b[j] ? 0 : 1))
      }
    }
    var i = a.count
    var j = b.count
    errors = d[i][j]
    // Avoid retaining key patterns from unrelated text or incomplete tests.
    let retainPairs = errors * 4 <= units
    while i > 0 || j > 0 {
      let want: Character
      let got: Character
      if i > 0 && j > 0 && a[i - 1] == b[j - 1] {
        i -= 1
        j -= 1
        continue
      }
      if i > 0 && j > 0 && d[i][j] == d[i - 1][j - 1] + 1 {
        i -= 1
        j -= 1
        want = a[i]
        got = b[j]
      } else if i > 0 && d[i][j] == d[i - 1][j] + 1 {
        i -= 1
        missed += 1
        want = a[i]
        got = "-"
      } else {
        j -= 1
        extra += 1
        want = "-"
        got = b[j]
      }
      if retainPairs
        && [want, got].allSatisfy({ $0 == "-" || $0 == " " || ($0.isASCII && $0.isLetter) })
      {
        pairs[String([want, got]), default: 0] += 1
      }
    }
  }
}

// Practice only. Freeze a per-layout estimate after the first five prompts.
// Individual touch positions exist only while the checked field is open.
struct TapOffset: Codable, Equatable, Sendable {
  var n = 0, dx = 0, dy = 0
  mutating func add(_ other: Self) {
    n += other.n
    dx += other.dx
    dy += other.dy
  }
}

// Per-layout empirical-Bayes spatial offset profile (7 keyboard regions).
// Stores only aggregate integer counts and centi-pitch sums — never text or raw coordinates.
struct SpatialProfile: Codable, Equatable, Sendable {
  var regions: [String: TapOffset] = [:]

  static let regionKeys = ["qwert", "yuiop", "asdfg", "hjkl", "zxc", "vbnm", " "]

  static func region(for key: Character) -> String {
    regionKeys.first(where: { $0.contains(key) }) ?? ""
  }

  // Regularized offset in key-pitch units, clamped for safety.
  func offset(for key: Character, prior: Double = 18.0) -> (dx: Double, dy: Double) {
    guard let s = regions[Self.region(for: key)], s.n >= 3 else { return (0, 0) }
    let denom = 100.0 * (prior + Double(s.n))
    let dx = key == " " ? 0.0 : Double(s.dx) / denom
    let dy = Double(s.dy) / denom
    return (max(-0.35, min(0.35, dx)), max(-0.35, min(0.35, dy)))
  }

  mutating func observe(key: Character, normalizedX: Double, normalizedY: Double, cap: Int = 400) {
    guard normalizedX.isFinite, normalizedY.isFinite,
      abs(normalizedX) <= 0.65, abs(normalizedY) <= 0.65
    else { return }
    let r = Self.region(for: key)
    guard !r.isEmpty else { return }
    var entry = regions[r] ?? TapOffset()
    if entry.n >= cap {
      entry.n = (entry.n * 3) / 4
      entry.dx = (entry.dx * 3) / 4
      entry.dy = (entry.dy * 3) / 4
    }
    entry.n += 1
    entry.dx += key == " " ? 0 : Int((100.0 * normalizedX).rounded())
    entry.dy += Int((100.0 * normalizedY).rounded())
    regions[r] = entry
  }

  mutating func merge(_ groups: [String: TapOffset], cap: Int = 400) {
    for (region, sample) in groups where Self.regionKeys.contains(region) && sample.n > 0 {
      var entry = regions[region] ?? TapOffset()
      entry.add(sample)
      while entry.n > cap {
        entry.n = (entry.n * 3) / 4
        entry.dx = (entry.dx * 3) / 4
        entry.dy = (entry.dy * 3) / 4
      }
      regions[region] = entry
    }
  }
}

struct SpatialProfiles: Codable, Equatable, Sendable {
  var layouts: [String: SpatialProfile] = [:]

  func profile(for layout: TypingLayout?) -> SpatialProfile? {
    guard let layout else { return nil }
    return layouts[layout.rawValue]
  }

  mutating func merge(_ groups: [String: TapOffset], for layout: TypingLayout, cap: Int = 400) {
    guard !groups.isEmpty else { return }
    var profile = layouts[layout.rawValue] ?? SpatialProfile()
    profile.merge(groups, cap: cap)
    layouts[layout.rawValue] = profile
  }
}

struct TapComparison: Codable {
  let trainingTaps: Int
  let units: Int
  let rawErrors: Int
  let adjustedErrors: Int
  let changedKeys: Int
  var correctedErrors: Int?
  var adjustedCorrectedErrors: Int?
}

// Replay inputs and outputs live only while finishing a verified Type test. The
// decoder sees the physical trace and release replay, never the prompt.
struct PracticeTaps {
  let text: String
  let points: [CGPoint?]
  let boxes: [Character: CGRect]

  var supported: Bool {
    text.count <= 256 && text.wholeMatch(of: /[A-Za-z ,.!?;\n]+/) != nil
      && text.firstMatch(of: /[a-zA-Z]\.[a-zA-Z]/) == nil
  }
}

struct PracticeReplay {
  let text: String
  // Number of output words for each expanded source token. Never serialized.
  var splits = [Int: Int]()
}

struct ShadowReadings {
  static let budget: TimeInterval = 0.100
  let supplement: String
  let gated: String
  let supplementChanges: Int
  let gatedChanges: Int
  let evaluatedWords: Int
  let protectedSplits: Int
}

enum DecoderSkip: String, Codable {
  case interrupted, edited, settings, layout, cancelled, unsupported, traceMismatch
  case replayUnavailable, overBudget, decoderUnavailable, unverified, controlMismatch
}

struct DecoderComparison: Codable {
  struct Result: Codable {
    let errors: Int
    let changes: Int
    let gainedWords: Int
    let lostWords: Int
  }
  let units: Int
  let baselineErrors: Int
  let supplement: Result
  let gated: Result
  let replayMS: Int
  let decoderMS: Int
  let evaluatedWords: Int?
  let protectedSplits: Int?

  // Compare target positions, so a harmful change is visible even when
  // another word improves in the same phrase. Match DecoderLab's tie order.
  static func hits(_ target: [String], _ text: String) -> Set<Int> {
    let words = FeedbackMeter.tokens(text)
    var rows = [Array(0...words.count)]
    for (i, a) in target.enumerated() {
      var row = [i + 1]
      for (j, b) in words.enumerated() {
        row.append(min(row[j] + 1, rows[i][j + 1] + 1, rows[i][j] + (a == b ? 0 : 1)))
      }
      rows.append(row)
    }
    var i = target.count, j = words.count, matched = Set<Int>()
    while i > 0 && j > 0 {
      if target[i - 1] == words[j - 1] {
        matched.insert(i - 1)
        i -= 1
        j -= 1
      } else if rows[i][j] == rows[i - 1][j - 1] + 1 {
        i -= 1
        j -= 1
      } else if rows[i][j] == rows[i - 1][j] + 1 {
        i -= 1
      } else {
        j -= 1
      }
    }
    return matched
  }

  init(target: String, control: String, readings: ShadowReadings, replayMS: Int, decoderMS: Int) {
    let base = PracticeDiff.typing(target, control)
    let expected = FeedbackMeter.tokens(target)
    let before = Self.hits(expected, control)
    func measure(_ text: String, _ changes: Int) -> Result {
      let after = Self.hits(expected, text)
      return Result(errors: PracticeDiff.typing(target, text).errors, changes: changes,
        gainedWords: after.subtracting(before).count, lostWords: before.subtracting(after).count)
    }
    units = base.units
    baselineErrors = base.errors
    supplement = measure(readings.supplement, readings.supplementChanges)
    gated = measure(readings.gated, readings.gatedChanges)
    self.replayMS = replayMS
    self.decoderMS = decoderMS
    evaluatedWords = readings.evaluatedWords
    protectedSplits = readings.protectedSplits
  }
}

// Numeric-only decoder comparison recovered from first-attempt words on phrases
// where the user backspaced, tapped a suggestion, or restarted the field.
struct EditedDecoderComparison: Codable, Equatable {
  let targetWords: Int
  let capturedWords: Int
  let editedWords: Int
  let controlMatched: Int
  let supplementMatched: Int
  let gatedMatched: Int
  let editedControlMatched: Int
  let editedSupplementMatched: Int
  let editedGatedMatched: Int
  let replayMS: Int
  let decoderMS: Int

  // Align captured first-attempt words against target tokens without passing
  // the target to any decoder. Only used for post-hoc edited-word attribution.
  static func align(_ attempts: [String], to target: [String]) -> [Int: String] {
    let n = attempts.count, m = target.count
    guard n > 0, m > 0 else { return [:] }
    var d = [Array(0...m)]
    for i in 1...n {
      var row = [i]
      let a = attempts[i - 1]
      for j in 1...m {
        let b = target[j - 1]
        let sub = a == b ? 0 : 1
        row.append(min(row[j - 1] + 1, d[i - 1][j] + 1, d[i - 1][j - 1] + sub))
      }
      d.append(row)
    }
    var map = [Int: String]()
    var i = n, j = m
    while i > 0 && j > 0 {
      if attempts[i - 1] == target[j - 1] {
        map[i - 1] = target[j - 1]
        i -= 1
        j -= 1
      } else if d[i][j] == d[i - 1][j - 1] + 1 {
        map[i - 1] = target[j - 1]
        i -= 1
        j -= 1
      } else if d[i][j] == d[i - 1][j] + 1 {
        i -= 1
      } else {
        j -= 1
      }
    }
    return map
  }
}

private struct EditedTapRecorder {
  struct Attempt {
    var letters = [Character]()
    var points = [CGPoint?]()
    var edited = false
    var afterSpace: CGPoint?
  }

  private var boxes: [Character: CGRect] = [:]
  private var committed = [Attempt]()
  private var current = Attempt()
  private var pending = [(Character, CGPoint?)]()
  private var replacingBackspaced = false

  mutating func land(_ key: Character, at point: CGPoint, grid: @autoclosure () -> [Character: CGRect]) {
    if boxes.isEmpty { boxes = grid() }
    if pending.count < 512 { pending.append((key, point)) }
  }

  mutating func symbolSpace() {
    if pending.count < 512 { pending.append((" ", nil)) }
  }

  mutating func resetAttempt() {
    committed.removeAll()
    current = Attempt()
    pending.removeAll()
    replacingBackspaced = false
  }

  mutating func recordChoice() {
    if !current.letters.isEmpty {
      current.edited = true
      if !replacingBackspaced && committed.count < 64 {
        committed.append(current)
      }
      current = Attempt()
      replacingBackspaced = false
    } else if !committed.isEmpty {
      committed[committed.count - 1].edited = true
    }
  }

  private mutating func takePoint(for char: Character) -> CGPoint? {
    guard let lower = char.lowercased().first else { return nil }
    if let first = pending.first, first.0 == lower {
      pending.removeFirst()
      return first.1
    }
    if let idx = pending.prefix(4).firstIndex(where: { $0.0 == lower }) {
      let point = pending[idx].1
      pending.removeSubrange(0...idx)
      return point
    }
    return nil
  }

  mutating func key(_ key: String) {
    if key == "delete" {
      if !current.letters.isEmpty {
        current.letters.removeLast()
        current.points.removeLast()
        current.edited = true
      } else if !committed.isEmpty {
        committed[committed.count - 1].edited = true
        replacingBackspaced = true
      }
      return
    }
    guard key.count == 1, let ch = key.first else { return }
    if ch == " " {
      let space = takePoint(for: " ")
      if !current.letters.isEmpty {
        if replacingBackspaced {
          replacingBackspaced = false
        } else if committed.count < 64 {
          current.afterSpace = space
          committed.append(current)
        }
        current = Attempt()
      }
      return
    }
    if ch.isASCII && ch.isLetter {
      let point = takePoint(for: ch)
      if current.letters.count < 24 {
        current.letters.append(ch)
        current.points.append(point)
      }
      return
    }
    if !current.letters.isEmpty {
      if replacingBackspaced {
        replacingBackspaced = false
      } else if committed.count < 64 {
        committed.append(current)
      }
      current = Attempt()
    } else if ch == "\n" {
      replacingBackspaced = false
    }
  }

  mutating func build() -> (taps: PracticeTaps, attempts: [Attempt])? {
    if !current.letters.isEmpty && !replacingBackspaced && committed.count < 64 {
      committed.append(current)
      current = Attempt()
    }
    guard boxes.count == 27, let spaceBox = boxes[" "] else { return nil }
    let spaceCenter = CGPoint(x: spaceBox.midX, y: spaceBox.midY)
    var kept = [Attempt]()
    var text = ""
    var points = [CGPoint?]()
    for attempt in committed {
      guard !attempt.letters.isEmpty, attempt.letters.count == attempt.points.count,
        attempt.points.allSatisfy({ $0 != nil })
      else { continue }
      let sep = kept.isEmpty ? 0 : 1
      guard text.count + sep + attempt.letters.count <= 256 else { break }
      if !kept.isEmpty {
        text.append(" ")
        points.append(kept.last?.afterSpace ?? spaceCenter)
      }
      for (ch, pt) in zip(attempt.letters, attempt.points) {
        text.append(ch)
        points.append(pt)
      }
      kept.append(attempt)
    }
    guard !kept.isEmpty else { return nil }
    let taps = PracticeTaps(text: text, points: points, boxes: boxes)
    guard taps.supported else { return nil }
    return (taps, kept)
  }
}

struct TapStudy {
  static let split = 5
  private var boxes: [Character: CGRect] = [:]
  private var taps: [(Character, CGPoint?)] = []
  private var periodStarts: [Int] = []
  private static let regions = ["qwert", "yuiop", "asdfg", "hjkl", "zxc", "vbnm", " "]
  private static func group(_ key: Character) -> String {
    regions.first(where: { $0.contains(key) }) ?? ""
  }

  mutating func land(_ key: Character, at point: CGPoint, grid: @autoclosure () -> [Character: CGRect]) {
    guard taps.count < 256 else { return }
    if boxes.isEmpty { boxes = grid() }
    taps.append((key, point))
  }

  mutating func symbolSpace() {
    if taps.count < 256 { taps.append((" ", nil)) }
  }

  mutating func periodShortcut(at index: Int) {
    periodStarts.append(index)
  }

  // Only replay shortcuts that actually fired, and only if both taps
  // still represent spaces. Keep the physical taps for raw scoring.
  private func formatted(_ text: String) -> String {
    guard !periodStarts.isEmpty else { return text }
    var chars = Array(text)
    for i in periodStarts where i >= 0 && i + 1 < chars.count && chars[i] == " " && chars[i + 1] == " " {
      chars[i] = "."
    }
    return String(chars)
  }

  func trace(_ input: String) -> PracticeTaps? {
    guard boxes.count == 27 else { return nil }
    var points = [CGPoint?]()
    var it = taps.makeIterator()
    for c in input {
      if c.isLetter || c == " " {
        guard let (key, point) = it.next(), String(key) == c.lowercased(),
          key == " " || point != nil else { return nil }
        points.append(point)
      } else {
        points.append(nil)
      }
    }
    guard it.next() == nil else { return nil }
    return PracticeTaps(text: formatted(input), points: points, boxes: boxes)
  }

  func score(
    _ input: String, round: PracticeRound, into signals: inout PracticeSignals,
    correct: (String) -> String?
  ) {
    guard round.runID != nil, let layout = signals.layout, signals.mixedLayout != true,
      signals.cancelled == 0, boxes.count == 27, let pitch = boxes["q"],
      pitch.width > 0, pitch.height > 0
    else { return }
    let raw = input.lowercased().filter { $0.isLetter || $0 == " " }
    guard Array(raw) == taps.map({ $0.0 }) else { return }
    let target = round.target.lowercased().filter { $0.isLetter || $0 == " " }
    if round.index < Self.split {
      let trimmed = raw.trimmingCharacters(in: .whitespaces)
      // If spaces are missing, align letters independently. Never shift
      // the intended labels for the remainder of the phrase.
      let skipSpaces = trimmed.count != target.count
      let expected = skipSpaces ? target.filter { $0 != " " } : target
      let aligned = skipSpaces ? taps.filter { $0.0 != " " } : Array(taps.prefix(trimmed.count))
      guard !raw.hasPrefix(" "), aligned.count == expected.count,
        zip(expected, aligned).filter({ $0 != $1.0 }).count * 4 <= expected.count
      else { return }
      var sums: [String: TapOffset] = [:]
      for (wanted, tap) in zip(expected, aligned) {
        guard let box = boxes[wanted], let point = tap.1 else { continue }
        let x = (point.x - box.midX) / box.width
        let y = (point.y - box.midY) / box.height
        guard abs(x) <= 0.65, abs(y) <= 0.65 else { continue }
        sums[Self.group(wanted), default: TapOffset()].add(TapOffset(
          n: 1, dx: wanted == " " ? 0 : Int((100*x).rounded()), dy: Int((100*y).rounded())))
      }
      let groups = sums.filter { $0.value.n >= 3 }
      if !groups.isEmpty { signals.tapGroups = groups }
      return
    }

    // No target enters the second-half decoder. Score its result only after
    // replay. Honor real slot sizes including Space and the extended A/L keys.
    guard let training = round.tapTraining?[layout.rawValue], !training.isEmpty else { return }
    var shifted: [Character: CGRect] = [:]
    for (key, box) in boxes {
      let sample = training[Self.group(key)] ?? TapOffset()
      let divisor = CGFloat(100 * (30 + sample.n))
      shifted[key] = box.offsetBy(
        dx: CGFloat(sample.dx) * box.width / divisor, dy: CGFloat(sample.dy) * box.height / divisor)
    }
    func distance(_ p: CGPoint, _ r: CGRect) -> (CGFloat, CGFloat) {
      let x = abs(p.x - r.midX), y = abs(p.y - r.midY)
      return (hypot(max(0, x - r.width / 2), max(0, y - r.height / 2)), hypot(x, y))
    }
    var replay = ""
    for (hit, point) in taps {
      guard let point else { replay.append(hit); continue }
      guard let base = shifted[hit], boxes[hit]?.contains(point) == true else { return }
      var best = hit, nearest = distance(point, base)
      for (key, box) in shifted {
        let cost = distance(point, box)
        if cost < nearest || (cost == nearest && best != hit && key < best) {
          best = key
          nearest = cost
        }
      }
      replay.append(best)
    }
    let original = PracticeDiff.typing(target, raw)
    signals.tapComparison = TapComparison(
      trainingTaps: training.values.reduce(0) { $0 + $1.n }, units: original.units,
      rawErrors: original.errors, adjustedErrors: PracticeDiff.typing(target, replay).errors,
      changedKeys: zip(raw, replay).filter { $0 != $1 }.count)
    // Compare identical correction settings and preserve punctuation, case
    // and word boundaries. The scorer alone sees the target.
    guard let control = correct(formatted(input)) else { return }
    var iterator = replay.makeIterator()
    var adjusted = ""
    for c in input {
      if c.isLetter || c == " " {
        guard let next = iterator.next() else { return }
        adjusted += c.isUppercase ? next.uppercased() : String(next)
      } else {
        adjusted.append(c)
      }
    }
    guard let candidate = input == adjusted ? control : correct(formatted(adjusted)) else { return }
    signals.tapComparison?.correctedErrors = PracticeDiff.typing(round.target, control).errors
    signals.tapComparison?.adjustedCorrectedErrors = PracticeDiff.typing(round.target, candidate).errors
  }
}

// Keep numeric measurements separate from the checked practice text.
struct PracticeSignals: Codable {
  var tapGroups: [String: TapOffset]?
  var tapComparison: TapComparison?
  var decoderComparison: DecoderComparison?
  var editedComparison: EditedDecoderComparison?
  var decoderControlMismatch: Bool?
  var decoderSkipped: DecoderSkip?
  var layout: TypingLayout?
  var mixedLayout: Bool?
  var wideKeyGaps: Bool?
  var hand: Int?
  var letters = 0, spaces = 0, deletes = 0, corrections = 0, choices = 0, swipes = 0
  var correctionUndos: Int?, spaceRepairs: Int?, spaceRepairUndos: Int?
  var touches = 0, cancelled = 0, edges = 0, dx = 0, dy = 0
  var intervalMS = 0, intervals = 0
  var firstAudioMS: Int?
  var micOpenMS: Int?, audioSetupMS: Int?, packetFrames: Int?, sampleRateHz: Int?
  var audioMS: Int?, leadingQuietMS: Int?, trailingQuietMS: Int?
  var lastWordMatched: Bool?
  var firstDraftMS: Int?
  var finishMS: Int?
  var speechEdits: Int?
  var firstWordMatched: Bool?, nameMatched: Bool?, paragraphMatched: Bool?, fillersRemoved: Bool?
  var failures = 0
  var retries: Int?
  var engine: String?
  var captureMS: Int?, recognitionMS: Int?, insertionMS: Int?
  var raw: PracticeDiff?
  var rawTyping: PracticeDiff?
  var fieldRestarted: Bool?
  var interrupted: Bool?
  var usedMic: Bool?
  var autocorrectEnabled: Bool?, keyPatternsActive: Bool?
  var reviewNextEnabled: Bool?, previousWordRepairs: Int?
  var activeKeyPatterns: [String]?
  var micToStopMS: Int?, dictations: Int?
}

// Never truncate an input and present it as the actual field contents.
private func practiceText(_ text: String) -> String? {
  guard !text.isEmpty, text.utf8.count <= 1024, text.count <= 256 else { return nil }
  return text
}

struct PracticeSpeech: Codable {
  let recognized: String
  let cleaned: String
}
struct PracticeReply: Codable {
  let id: UUID
  let signals: PracticeSignals
  var rawTaps: String?
  var speech: PracticeSpeech?
  // Round-specific equality check. Never copied into a score or export.
  var controlDigest: Data?
  var activeDigest: Data?

  static func digest(_ id: UUID, _ text: String) -> Data {
    Data(SHA256.hash(data: Data((id.uuidString + text).utf8)))
  }
}

// Only constructed for a verified round. Send text only on submission.
final class PracticeTrace {
  enum Correction {
    case applied(split: Bool, previousWord: Bool = false)
    case undone(split: Bool)
  }

  let round: PracticeRound
  var signals = PracticeSignals()
  private var sequence = ""
  private var speech: PracticeSpeech?
  private var previous: TimeInterval?
  private var clean = true
  private var study = TapStudy()
  private var edited = EditedTapRecorder()
  func periodShortcut() {
    guard clean, round.mode == .type, sequence.hasSuffix("  ") else { return }
    study.periodShortcut(at: sequence.count - 2)
  }
  func symbolSpace() {
    guard round.mode == .type else { return }
    if clean { study.symbolSpace() }
    if signals.interrupted != true { edited.symbolSpace() }
  }
  func land(_ key: Character, at point: CGPoint, grid: @autoclosure () -> [Character: CGRect]) {
    guard round.mode == .type else { return }
    let boxes = grid()
    if clean { study.land(key, at: point, grid: boxes) }
    if signals.interrupted != true { edited.land(key, at: point, grid: boxes) }
  }
  func choice() {
    guard round.mode == .type, signals.interrupted != true else { return }
    signals.choices += 1
    edited.recordChoice()
  }
  init(_ round: PracticeRound) { self.round = round }

  // UIKit can replace the keyboard during a rotation or display switch.
  // An explicit globe change, cursor move or any input still breaks the trace.
  var untouched: Bool {
    clean && previous == nil && signals.interrupted != true && signals.usedMic != true
      && signals.touches == 0 && signals.choices == 0 && signals.swipes == 0
      && signals.dictations == nil
  }

  // A manual edit invalidates the tap sequence. Keep event counts only,
  // including an immediate undo via Backspace or the suggestion strip.
  func correction(_ event: Correction) {
    guard round.mode == .type, signals.interrupted != true else { return }
    switch event {
    case .applied(let split, let previousWord):
      signals.corrections += 1
      if previousWord { signals.previousWordRepairs = (signals.previousWordRepairs ?? 0) + 1 }
      if split { signals.spaceRepairs = (signals.spaceRepairs ?? 0) + 1 }
    case .undone(let split):
      signals.correctionUndos = (signals.correctionUndos ?? 0) + 1
      if split { signals.spaceRepairUndos = (signals.spaceRepairUndos ?? 0) + 1 }
    }
  }

  func observeLayout(
    _ layout: TypingLayout?, patterns: [String]?, wideKeyGaps: Bool = true, hand: Int = 0
  ) {
    guard round.mode == .type, signals.mixedLayout != true else { return }
    guard let layout, signals.layout == nil || signals.layout == layout,
      signals.wideKeyGaps == nil || signals.wideKeyGaps == wideKeyGaps,
      signals.hand == nil || signals.hand == hand
    else {
      signals.layout = nil
      signals.wideKeyGaps = nil
      signals.hand = nil
      signals.mixedLayout = true
      signals.keyPatternsActive = false
      signals.activeKeyPatterns = nil
      return
    }
    signals.layout = layout
    signals.wideKeyGaps = wideKeyGaps
    signals.hand = hand
    signals.keyPatternsActive = patterns?.isEmpty == false
    signals.activeKeyPatterns = patterns
  }

  func touch(x: Double, y: Double) {
    guard round.mode == .type, signals.touches < 256 else { return }
    signals.touches += 1
    signals.dx += Int((min(max(x, -1), 1) * 100).rounded())
    signals.dy += Int((min(max(y, -1), 1) * 100).rounded())
    if max(abs(x), abs(y)) >= 0.4 { signals.edges += 1 }
  }
  func key(_ key: String, time: TimeInterval, startingOver: Bool = false) {
    guard round.mode == .type, signals.interrupted != true else { return }
    if round.runID != nil && key == "\n" { return }
    // A host-side clear or select-all replacement can bypass Delete.
    // Keep the final field and total effort, never combine two attempts.
    if startingOver && previous != nil {
      signals.fieldRestarted = true
      invalidateSequence()
      edited.resetAttempt()
    }
    if let previous {
      signals.intervalMS += max(0, Int(min(300, time - previous) * 1000))
      signals.intervals += 1
    }
    previous = time
    edited.key(key)
    if key == "delete" {
      signals.deletes += 1
      invalidateSequence()
      return
    }
    if key == " " { signals.spaces += 1 }
    if key.first?.isLetter == true { signals.letters += 1 }
    guard clean, key.count == 1, sequence.count < 256 else {
      invalidateSequence()
      return
    }
    sequence += key
  }
  func invalidateSequence() {
    clean = false
    study = TapStudy()
    sequence = ""
  }
  func interrupted() {
    signals.interrupted = true
    invalidateSequence()
    edited = EditedTapRecorder()
    speech = nil
  }
  func spoken(
    _ text: String, recognized: String? = nil, start: Int?, draft: Int?, finish: Int,
    route: String? = nil
  ) {
    guard round.mode == .speak, signals.interrupted != true else { return }
    signals.dictations = (signals.dictations ?? 0) + 1
    // A second dictation means a single recognizer result no longer
    // represents the whole field. Keep only the final field in that case.
    speech = nil
    if signals.dictations == 1, let recognized, let original = practiceText(recognized),
      let cleaned = practiceText(text)
    {
      speech = PracticeSpeech(recognized: original, cleaned: cleaned)
    }
    if let code = route?.components(separatedBy: " · ").first,
      ["CPU", "Apple", "Apple Dictation", "Parakeet", "Fluid Speech", "Fluid Speech Mini", "Fluid Speech Pro", "Nemotron", "retry"].contains(code)
    {
      signals.engine = code == "retry" ? "Fluid Speech" : code
    } else {
      signals.engine = nil
    }
    signals.firstAudioMS = start
    signals.firstDraftMS = draft
    signals.finishMS = finish
    let target = FeedbackMeter.tokens(round.target)
    let recognized = FeedbackMeter.tokens(String(text.prefix(256)))
    signals.firstWordMatched = recognized.first == target.first
    signals.lastWordMatched = recognized.last == target.last
    if target.contains("robin") { signals.nameMatched = recognized.contains("robin") }
    if round.target.contains("\n\n") {
      signals.paragraphMatched =
        text.components(separatedBy: "\n\n").count == 2
        && !text.contains("\n\n\n")
      signals.fillersRemoved = !recognized.contains { $0.wholeMatch(of: /u+m+|u+h+/) != nil }
    }
    signals.speechEdits = FeedbackMeter.distance(target, recognized)
  }
  func finish(
    neighbor: (UInt8, UInt8) -> Bool, checking: Bool = true, includeEdited: Bool = false,
    activeLive: Bool = false,
    correct: (String) -> PracticeReplay? = { _ in nil },
    shadow: ((PracticeTaps, PracticeReplay) -> ShadowReadings?)? = nil
  ) -> PracticeReply {
    if !checking || !round.active() { interrupted() }
    var taps: String?
    var digest: Data?
    var liveDigest: Data?
    if round.mode == .type && clean && !sequence.isEmpty && signals.choices == 0
      && signals.swipes == 0 && signals.usedMic != true
    {
      taps = practiceText(sequence)
      var raw = PracticeDiff(
        round.target, sequence.trimmingCharacters(in: .whitespacesAndNewlines), mode: .type)
      // Retain only gaps, spaces and substitutions the decoder can actually use.
      raw.pairs = raw.pairs.filter { code, _ in
        if code.contains(" ") || code.contains("-") { return true }
        return code.utf8.count == 2 && neighbor(code.utf8.first!, code.utf8.last!)
      }
      signals.raw = raw
      signals.rawTyping = PracticeDiff.typing(round.target, sequence)
    }

    var replay: (input: String, output: String)?
    var builtEdited: (taps: PracticeTaps, attempts: [EditedTapRecorder.Attempt])?
    if checking, round.mode == .type, round.runID != nil, let shadow {
      func compare() -> DecoderSkip? {
        if signals.interrupted == true { return .interrupted }
        if signals.cancelled != 0 { return .cancelled }
        if !clean || signals.deletes != 0 || signals.fieldRestarted == true
          || signals.choices != 0 || signals.swipes != 0 || signals.usedMic == true { return .edited }
        guard signals.autocorrectEnabled == true, signals.reviewNextEnabled == true else { return .settings }
        guard signals.layout != nil, signals.mixedLayout != true else { return .layout }
        guard taps != nil, signals.letters > 0 else { return .unsupported }
        guard let input = study.trace(sequence) else { return .traceMismatch }
        guard input.supported else { return .unsupported }
        let start = ProcessInfo.processInfo.systemUptime
        guard let control = correct(input.text), practiceText(control.text) != nil else { return .replayUnavailable }
        replay = (input.text, control.text)
        let split = ProcessInfo.processInfo.systemUptime
        let result = shadow(input, control)
        let end = ProcessInfo.processInfo.systemUptime
        guard let readings = result, practiceText(readings.supplement) != nil,
          practiceText(readings.gated) != nil else {
          return end - split >= ShadowReadings.budget ? .overBudget : .decoderUnavailable
        }
        signals.decoderComparison = DecoderComparison(
          target: round.target, control: control.text, readings: readings,
          replayMS: Int(((split - start) * 1000).rounded()),
          decoderMS: Int(((end - split) * 1000).rounded()))
        digest = PracticeReply.digest(round.id, control.text)
        if activeLive { liveDigest = PracticeReply.digest(round.id, readings.supplement) }
        return nil
      }
      signals.decoderSkipped = compare()
      if includeEdited, signals.decoderComparison == nil, signals.decoderSkipped == .edited,
        signals.interrupted != true, signals.cancelled == 0,
        signals.autocorrectEnabled == true, signals.reviewNextEnabled == true,
        signals.layout != nil, signals.mixedLayout != true,
        signals.usedMic != true, signals.swipes == 0,
        let captured = edited.build()
      {
        builtEdited = captured
        let start = ProcessInfo.processInfo.systemUptime
        if let control = correct(captured.taps.text), practiceText(control.text) != nil {
          let split = ProcessInfo.processInfo.systemUptime
          if let readings = shadow(captured.taps, control),
            practiceText(readings.supplement) != nil, practiceText(readings.gated) != nil
          {
            let end = ProcessInfo.processInfo.systemUptime
            let expected = FeedbackMeter.tokens(round.target)
            let rawTokens = captured.attempts.map { String($0.letters).lowercased() }
            let aligned = EditedDecoderComparison.align(rawTokens, to: expected)
            func slotWords(_ text: String) -> [Int: String] {
              let words = FeedbackMeter.tokens(text)
              var out = [Int: String]()
              var cursor = 0
              for i in captured.attempts.indices {
                let count = control.splits[i] ?? 1
                guard count > 0, cursor + count <= words.count else { break }
                out[i] = words[cursor..<(cursor + count)].joined(separator: " ")
                cursor += count
              }
              return out
            }
            let baseSlots = slotWords(control.text)
            let suppSlots = slotWords(readings.supplement)
            let gateSlots = slotWords(readings.gated)
            var editedCount = 0, edBase = 0, edSupp = 0, edGate = 0
            for (i, attempt) in captured.attempts.enumerated() where attempt.edited {
              editedCount += 1
              if let goal = aligned[i] {
                if baseSlots[i] == goal { edBase += 1 }
                if suppSlots[i] == goal { edSupp += 1 }
                if gateSlots[i] == goal { edGate += 1 }
              }
            }
            signals.editedComparison = EditedDecoderComparison(
              targetWords: expected.count,
              capturedWords: captured.attempts.count,
              editedWords: editedCount,
              controlMatched: DecoderComparison.hits(expected, control.text).count,
              supplementMatched: DecoderComparison.hits(expected, readings.supplement).count,
              gatedMatched: DecoderComparison.hits(expected, readings.gated).count,
              editedControlMatched: edBase,
              editedSupplementMatched: edSupp,
              editedGatedMatched: edGate,
              replayMS: Int(((split - start) * 1000).rounded()),
              decoderMS: Int(((end - split) * 1000).rounded()))
          }
        }
      }
    }
    if checking, taps != nil {
      study.score(sequence, round: round, into: &signals) { text in
        if let replay, replay.input == text { return replay.output }
        return correct(text)?.text
      }
    }
    // Learn spatial tap offsets from unedited target-aligned words inside edited
    // training phrases so users who press Backspace during calibration still train
    // their per-layout SpatialProfile.
    if checking, round.mode == .type, round.runID != nil, round.index < TapStudy.split,
      signals.tapGroups == nil, signals.interrupted != true, signals.cancelled == 0,
      signals.layout != nil, signals.mixedLayout != true,
      signals.usedMic != true, signals.swipes == 0,
      let captured = builtEdited ?? edited.build()
    {
      let boxes = captured.taps.boxes
      let expected = FeedbackMeter.tokens(round.target)
      let rawTokens = captured.attempts.map { String($0.letters).lowercased() }
      let aligned = EditedDecoderComparison.align(rawTokens, to: expected)
      var sums = [String: TapOffset]()
      for (i, attempt) in captured.attempts.enumerated() where !attempt.edited {
        guard let goal = aligned[i], goal.count == attempt.letters.count,
          attempt.letters.count == attempt.points.count,
          goal.allSatisfy({ $0.isASCII && $0.isLetter })
        else { continue }
        let mismatches = zip(rawTokens[i], goal).filter { $0 != $1 }.count
        guard mismatches <= 1 else { continue }
        for (wanted, point) in zip(goal, attempt.points) {
          guard let point, let box = boxes[wanted], box.width > 0, box.height > 0 else { continue }
          let x = (point.x - box.midX) / box.width
          let y = (point.y - box.midY) / box.height
          guard x.isFinite, y.isFinite, abs(x) <= 0.65, abs(y) <= 0.65 else { continue }
          let region = SpatialProfile.region(for: wanted)
          guard !region.isEmpty else { continue }
          sums[region, default: TapOffset()].add(
            TapOffset(n: 1, dx: Int((100 * x).rounded()), dy: Int((100 * y).rounded())))
        }
        if let sp = attempt.afterSpace, let box = boxes[" "], box.width > 0, box.height > 0 {
          let x = (sp.x - box.midX) / box.width
          let y = (sp.y - box.midY) / box.height
          if x.isFinite, y.isFinite, abs(x) <= 0.65, abs(y) <= 0.65 {
            sums[" ", default: TapOffset()].add(
              TapOffset(n: 1, dx: 0, dy: Int((100 * y).rounded())))
          }
        }
      }
      let groups = sums.filter { $0.value.n >= 3 }
      if !groups.isEmpty { signals.tapGroups = groups }
    }
    defer {
      study = TapStudy()
      edited = EditedTapRecorder()
      sequence = ""
      speech = nil
    }
    return PracticeReply(
      id: round.id, signals: signals, rawTaps: taps, speech: speech, controlDigest: digest,
      activeDigest: liveDigest)
  }
}

struct PracticeComparison: Codable {
  let target: String
  let finalText: String
  var rawTaps: String?
  var speech: PracticeSpeech?
  var spokenPrompt: String?

  init?(_ round: PracticeRound, response: String, reply: PracticeReply?) {
    guard round.checking == true, round.active(), let reply, reply.id == round.id,
      reply.signals.interrupted != true, let field = practiceText(response)
    else { return nil }
    let signals = reply.signals
    target = round.target
    finalText = field
    switch round.mode {
    case .type:
      guard signals.usedMic != true,
        signals.letters > 0 || signals.swipes > 0 || signals.choices > 0
      else {
        return nil
      }
      if signals.raw != nil, signals.deletes == 0, signals.swipes == 0, signals.choices == 0 {
        rawTaps = reply.rawTaps.flatMap(practiceText)
      }
    case .speak:
      guard signals.usedMic == true, signals.speechEdits != nil else { return nil }
      if round.prompt != round.target { spokenPrompt = round.prompt }
      if signals.dictations == 1 { speech = reply.speech }
    }
  }
}

struct PracticeScore: Codable, Identifiable {
  let id: UUID
  let runID: UUID?
  let promptID: Int?
  let deck: PracticeDeck?
  var prompt: String {
    promptID.flatMap { PracticeDeck.cue($0, mode: mode)?.prompt }
      ?? PracticeRound.prompt(mode, index)
  }
  let build: String
  let mode: PracticeMode
  let index: Int
  let elapsedMS: Int
  let diff: PracticeDiff
  let exact: Bool
  var signals: PracticeSignals?
  // Prior Type results were confirmed to have been on the outer portrait
  // screen. Never infer a screen for a missing measurement on newer builds.
  mutating func classifyLegacy() {
    if mode == .type, ["10", "11", "12", "13"].contains(build),
      signals?.layout == nil, signals?.mixedLayout != true
    {
      signals?.layout = .outerPortrait
    }
  }
  var typing: PracticeDiff?
  var punctuationMatches: Bool?
  var longWordMatched: Bool?
  var comparison: PracticeComparison?
  var interrupted: Bool {
    if signals?.interrupted == true { return true }
    // Build 10 had no end marker. A large gap between field edits and
    // the recorded key intervals makes these old comparisons unreliable.
    guard mode == .type, build == "10", let signals, signals.raw != nil else { return false }
    return elapsedMS > signals.intervalMS + 1000
  }
  var accuracy: Int {
    let diff = typing ?? self.diff
    return max(0, 100 - Int((Double(diff.errors) * 100 / Double(max(1, diff.units))).rounded()))
  }
  init(_ round: PracticeRound, response: String, elapsed: Int, build: String, reply: PracticeReply?)
  {
    id = round.id
    runID = round.runID
    promptID = round.promptID
    deck = round.index == 0 ? round.deck : nil
    mode = round.mode
    index = round.index
    self.build = build
    // A single insertion can be the field's first and last change. Time a
    // clean Speak attempt from mic press, even if the UI saw no drafts.
    if mode == .speak, reply?.id == id, let s = reply?.signals,
      s.usedMic == true, s.dictations == 1, s.interrupted != true,
      s.failures == 0, (s.retries ?? 0) == 0,
      let recording = s.micToStopMS, (0...120000).contains(recording),
      let finish = s.finishMS, (0...120000).contains(finish)
    {
      elapsedMS = recording + finish
    } else {
      elapsedMS = elapsed
    }
    let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
    var final = PracticeDiff(round.target, trimmed, mode: mode)
    final.pairs = [:]
    diff = final
    exact = round.target == trimmed
    if let word = FeedbackMeter.tokens(round.target).first(where: { $0.count >= 10 }) {
      longWordMatched = FeedbackMeter.tokens(String(trimmed.prefix(256))).contains(word)
    }
    if mode == .type {
      typing = PracticeDiff.typing(round.target, trimmed)
      punctuationMatches =
        round.target.filter(\.isPunctuation) == trimmed.prefix(256).filter(\.isPunctuation)
    }
    signals = reply?.id == id ? reply?.signals : nil
    // Host editing, shortcuts and the toolbar can produce a different
    // baseline. Report a downstream comparison only on matching scores.
    if signals?.tapComparison?.correctedErrors != typing?.errors {
      signals?.tapComparison?.correctedErrors = nil
      signals?.tapComparison?.adjustedCorrectedErrors = nil
    }
    comparison = PracticeComparison(round, response: response, reply: reply)
    if let result = signals?.decoderComparison {
      guard mode == .type, comparison?.rawTaps != nil, let digest = reply?.controlDigest else {
        signals?.decoderComparison = nil
        if mode == .type, round.checking == true { signals?.decoderSkipped = .unverified }
        return
      }
      let responseDigest = PracticeReply.digest(id, response)
      let matchedControl = digest == responseDigest && result.baselineErrors == typing?.errors
      let matchedActive =
        reply?.activeDigest == responseDigest && result.supplement.errors == typing?.errors
      if !matchedControl && !matchedActive {
        signals?.decoderComparison = nil
        signals?.decoderControlMismatch = true
        signals?.decoderSkipped = .controlMismatch
      }
    }
  }
}

struct PracticeBook: Codable {
  private static let limit = 32
  var scores = [PracticeScore]()
  // Only IDs outlive the score window. Older books seed recency from saved scores.
  var recentPromptIDs: [Int]?
  private var recent: [Int] { recentPromptIDs ?? scores.compactMap(\.promptID) }
  var profiles: [String: KeyPatterns]?

  // Pool characters, not phrase percentages. Never infer spacing for
  // older scores, or use the corrected field when raw taps are missing.
  func tapErrors(build: String, layout: TypingLayout, hand: Int, wide: Bool)
    -> (errors: Int, units: Int)
  {
    var errors = 0, units = 0
    for row in scores where row.mode == .type && row.build == build && !row.interrupted {
      guard let s = row.signals, s.layout == layout, s.mixedLayout != true,
        s.hand == hand, s.wideKeyGaps == wide, let raw = s.rawTyping, raw.units > 0
      else { continue }
      errors += raw.errors
      units += raw.units
    }
    return (errors, units)
  }

  func training(for round: PracticeRound) -> [String: [String: TapOffset]]? {
    guard round.mode == .type, round.index >= TapStudy.split, let run = round.runID else { return nil }
    var sums: [String: [String: TapOffset]] = [:]
    for row in scores where row.runID == run && row.mode == .type && row.index < TapStudy.split {
      guard !row.interrupted, let signals = row.signals, let layout = signals.layout,
        signals.mixedLayout != true, let groups = signals.tapGroups
      else { continue }
      for (key, value) in groups {
        sums[layout.rawValue, default: [:]][key, default: TapOffset()].add(value)
      }
    }
    return sums.isEmpty ? nil : sums
  }

  func patterns(for layout: TypingLayout) -> KeyPatterns {
    profiles?[layout.rawValue] ?? KeyPatterns()
  }
  // Re-evaluate retained counts after a decoder upgrade without requiring
  // another round. A profile must already have been enabled by the user.
  func refreshEnabledPatterns(in prefs: inout Preferences) {
    for layout in TypingLayout.allCases {
      guard let profile = profiles?[layout.rawValue], prefs.patterns(for: layout) != nil else {
        continue
      }
      prefs.setPatterns(profile.boosts, for: layout)
    }
  }
  mutating func prepareProfiles() {
    guard profiles == nil else { return }
    profiles = [:]
    for i in scores.indices.reversed() {
      scores[i].classifyLegacy()
      recordPatterns(scores[i])
    }
  }
  private mutating func recordPatterns(_ score: PracticeScore) {
    guard score.mode == .type, !score.interrupted, let signals = score.signals,
      let layout = signals.layout, signals.mixedLayout != true, signals.usedMic != true,
      let raw = signals.raw, raw.units >= 10, raw.errors * 4 <= raw.units
    else { return }
    profiles?[layout.rawValue, default: KeyPatterns()].add(raw.pairs)
  }
  // Resume at the first unsaved prompt. A completed run or an older build
  // starts a fresh set, even if a previous score reused a prompt number.
  func start(_ mode: PracticeMode, build: String) -> PracticeRound {
    if let rows = latestRun(mode, build: build)?.scores, let run = rows.first?.runID,
      rows.count < PracticeRound.prompts.count, rows.map(\.index) == Array(rows.indices),
      // An old partial set may have been pushed out by runs in the other mode.
      // Only resume it if all ten results will still fit when it finishes.
      scores.prefix(Self.limit - PracticeRound.prompts.count + rows.count)
        .contains(where: { $0.runID == run && $0.index == 0 })
    {
      return PracticeRound(mode, rows.count, runID: run, deck: rows.first?.deck)
    }
    let deck = PracticeDeck.draw(mode, avoiding: recent)
    return PracticeRound(mode, 0, runID: UUID(), deck: deck)
  }
  func latestRun(_ mode: PracticeMode, build: String) -> PracticeBook? {
    guard let id = scores.first(where: { $0.mode == mode && $0.build == build })?.runID else {
      return nil
    }
    let rows = scores.filter { $0.runID == id && $0.mode == mode && $0.build == build }
    return PracticeBook(scores: rows.sorted { $0.index < $1.index })
  }
  var report: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return (try? String(decoding: encoder.encode(PracticeBook(scores: scores)), as: UTF8.self))
      ?? ""
  }
  mutating func add(_ score: PracticeScore) {
    guard
      !scores.contains(where: {
        $0.id == score.id
          || (score.runID != nil && $0.runID == score.runID && $0.index == score.index)
      })
    else { return }
    prepareProfiles()
    var score = score
    score.classifyLegacy()
    recordPatterns(score)
    if let id = score.promptID {
      recentPromptIDs = [id] + recent.filter { $0 != id }
    }
    scores.insert(score, at: 0)
    scores = Array(scores.prefix(Self.limit))
  }
}

// Keep per-screen pair counts independent of the rolling text history.
// No text, identifiers or touch coordinates belong in these samples.
struct KeyPatterns: Codable {
  private var samples = [[String: Int]]()
  var count: Int { samples.count }
  mutating func add(_ pairs: [String: Int]) {
    samples.insert(pairs, at: 0)
    samples = Array(samples.prefix(32))
  }
  var recurring: [(code: String, count: Int, hits: Int, eligible: Bool)] {
    var counts = [String: Int]()
    var hits = [String: Int]()
    var byTarget = [Character: Int]()
    for pairs in samples {
      var seen = Set<Character>()
      for (code, occurrences) in pairs where occurrences > 0 {
        counts[code, default: 0] += 1
        hits[code, default: 0] += occurrences
        if code.count == 2, code.allSatisfy(\.isLetter), let expected = code.first {
          seen.insert(expected)
        }
      }
      for expected in seen { byTarget[expected, default: 0] += 1 }
    }
    // A target needs three independent rounds. Only a specific neighboring
    // key seen at least three times across multiple rounds can be boosted.
    return counts.filter { $0.value >= 2 }.map { code, rounds in
      let total = hits[code, default: 0]
      let letters =
        total >= 3 && code.count == 2 && code.allSatisfy(\.isLetter)
        && byTarget[code.first!, default: 0] >= 3
      // A space slip needs the same bottom-row key in three distinct
      // phrases. A missed tap or a different stray key cannot qualify it.
      let space = rounds >= 3 && (code == " n" || code == " b")
      return (code, rounds, total, letters || space)
    }.sorted { a, b in
      if a.3 != b.3 { return a.3 }
      if a.1 != b.1 { return a.1 > b.1 }
      if a.2 != b.2 { return a.2 > b.2 }
      return a.0 < b.0
    }
  }
  var boosts: [String] {
    Array(recurring.filter(\.eligible).prefix(8).map(\.code))
  }
}
