// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Cues} from "./Cues.sol";
import {Profile} from "./Profile.sol";

/// The caller carries one word of context, not a transcript or an account on chain.
library Dialogue {
    // Class IDs match the decoder, except for three routing signals in contextual-only slots.
    uint8 private constant FOLLOW_UP = 24;
    uint8 private constant ASK_NAME = 25;
    uint8 private constant GUIDE = 26;
    uint8 private constant WAKE = 24;
    uint8 private constant COMFORT = 25;
    uint8 private constant REFLECTION = 26;
    uint8 private constant RECALL = 28;
    uint8 private constant MEETING = 29;
    uint8 private constant NO_NAME = 30;
    uint8 private constant LISTENING = 31;
    uint8 private constant SHARED = 34;
    uint8 private constant JOKE = 19;
    uint8 private constant LAUGHTER = 35;
    uint8 private constant STORY = 37;
    uint8 private constant TIRED = 40;
    uint8 private constant HUG = 42;
    uint8 private constant MISSED = 43;
    uint8 private constant FAMILIAR = 45;
    uint8 private constant MEAL = 47;
    uint8 private constant MEAL_DETAIL = 48;
    uint8 private constant MEAL_RECALL = 49;
    uint8 private constant NO_MEAL = 50;
    uint8 private constant STILL_HERE = 51;
    uint8 private constant BALANCE = 52;
    uint8 private constant BETWEEN_CALLS = 55;
    uint8 private constant ADDRESS_HELP = 57;
    uint8 private constant WALK = 58;
    uint8 private constant ENCORE = 61;
    uint8 private constant RECAP = 62;
    uint8 private constant MEMORY = 18;
    uint8 private constant THANKS = 15;
    uint8 private constant NICE = 41;
    uint8 private constant PAUSE = 54;
    uint8 private constant IDENTITY = 2;
    uint8 private constant COLOR = 36;
    uint8 private constant ABOUT_PETS = 78;
    uint8 private constant ABSTAIN = 80;
    uint8 private constant LEARNING = 81;
    uint8 private constant EXECUTION = 84;
    uint8 private constant SENSES = 86;
    // These replies don't replace a pending story/joke follow-up.
    uint256 private constant KEEP_HOOK =
        (1 << NICE) | (1 << LAUGHTER) | (1 << THANKS) | (1 << MISSED) |
        (1 << ABSTAIN) | (1 << 23) | (1 << LISTENING);
    uint256 private constant ASKS_IDENTITY = 1 << 12;
    uint256 private constant MORE = 1 << 13;
    uint256 private constant YOURS = 1 << 14;
    uint256 private constant MINE = 1 << 16;
    uint256 private constant MY_NAME = 1 << 17;
    uint256 private constant PET_PRONOUN = 1 << 18;
    uint256 private constant NETWORK = 1 << 19;
    uint256 private constant EXPERIENCE = 1 << 20;
    uint256 private constant INQUIRY = 1 << 21;
    uint256 private constant ANIMAL = 1 << 22;
    uint256 private constant NAMING = 1 << 23;
    uint256 private constant TRANSLATION = 1 << 24;
    uint256 private constant INTERVAL = 1 << 25;
    uint256 private constant ANALOGY = 1 << 26;
    uint256 private constant OWNS = 1 << 27;
    uint256 private constant ANIMAL_NOUN = 1 << 28;
    uint256 private constant PAST_MOOD = 1 << 29;
    uint256 private constant REMIND = 1 << 30;
    uint256 private constant NEW_CHAT = 1 << 31;
    uint256 private constant RETENTION = 1 << 32;
    uint256 private constant NAME = 1 << 33;
    uint256 private constant SHADE = 1 << 34;
    uint256 private constant CHOICE = 1 << 35;
    uint256 private constant FOR_ME = 1 << 36;
    uint256 private constant FOOD = 1 << 37;
    uint256 private constant LAUGH = 1 << 38;
    uint256 private constant HUMOR = 1 << 39;
    uint256 private constant PET_OWNER = 1 << 40;
    uint256 private constant OWN_NAME = 1 << 41;
    uint256 private constant SPECIES = 1 << 42;
    uint256 private constant CITY = 1 << 43;
    uint256 private constant THIRD_PERSON = 1 << 44;
    uint256 private constant RESIDENCE = 1 << 45;
    uint256 private constant REQUEST = 1 << 46;
    uint256 private constant MULTIPLE = 1 << 47;
    uint256 private constant YOUR_NAME = 1 << 48;
    uint256 private constant DISCLOSURE = 1 << 49;
    uint256 private constant TRAVEL = 1 << 50;
    uint256 private constant ON_CHAIN = 1 << 51;
    uint256 private constant PERSONA = 1 << 52;
    uint256 private constant TALK = 1 << 54;
    uint256 private constant OPEN_UP = 1 << 55;
    uint256 private constant SALUTATION = 1 << 56;
    uint256 private constant CLOCK = 1 << 57;
    uint256 private constant TIMEZONE = 1 << 58;
    uint256 private constant ACTIVITY = 1 << 59;
    uint256 private constant ABOUT_YOU = 1 << 60;
    uint256 private constant DETAIL = 1 << 61;
    uint256 private constant FRIEND = 1 << 62;
    uint256 private constant STRONG_MOOD = 1 << 64;
    uint256 private constant ANECDOTE = 1 << 65;
    uint256 private constant FELT = 1 << 66;
    uint256 private constant TECHNICAL = 1 << 67;
    uint256 private constant THEIR_NAME = 1 << 68;
    uint256 private constant ERASE = 1 << 69;
    uint256 private constant EVERYTHING = 1 << 70;
    uint256 private constant HAD = 1 << 71;
    uint256 private constant RETRIEVE = 1 << 72;
    uint256 private constant YOU_USE = 1 << 73;
    uint256 private constant DIRECT = 1 << 74;
    uint256 private constant POLITE = 1 << 75;
    uint256 private constant HYPOTHETICAL = 1 << 76;
    uint256 private constant DOMAIN = 1 << 77;
    uint256 private constant REAL_PET = 1 << 78;
    uint256 private constant SELF = 1 << 79;
    uint256 private constant DELIGHT = 1 << 80;
    uint256 private constant REPEAT = 1 << 81;
    uint256 private constant CREATIVE = 1 << 82;
    uint256 private constant OPTIONS = 1 << 83;
    uint256 private constant ABILITY = 1 << 84;
    uint256 private constant POSSESSIVE = 1 << 86;
    uint256 private constant BARE_FAVORITE = 1 << 87;
    uint256 private constant EXCLUDE = 1 << 88;
    uint256 private constant NEGATED = 1 << 89;
    uint256 private constant ASKS_YOU = 1 << 91;
    uint256 private constant FEEL = 1 << 92;
    uint256 private constant OF_MINE = 1 << 100;
    uint256 private constant PROFILE = type(uint256).max << 16;
    uint256 private constant PERSONAL = 1 | 16; // first- or second-person cues
    uint256 private constant QUESTION = 32;

    error PromptTooLong();

    function height() private view returns (string memory text) {
        // A uint256 has at most 78 decimal digits. Fill the string backwards
        // in one pass; the length word precedes the first digit.
        assembly ("memory-safe") {
            let end := add(mload(0x40), 128)
            mstore(0x40, end)
            let pos := end
            let n := number()
            for {} 1 {} {
                pos := sub(pos, 1)
                mstore8(pos, add(48, mod(n, 10)))
                n := div(n, 10)
                if iszero(n) { break }
            }
            text := sub(pos, 32)
            mstore(text, sub(end, pos))
        }
    }

    function continuation(bytes memory cues, uint8 previous) private pure returns (uint8) {
        // The last section of the router contains one continuation per topic.
        uint256 count = uint8(cues[1]);
        return previous < count ? uint8(cues[cues.length - count + previous]) : LISTENING;
    }

    // Combine the slots asked for, separately from the slots already filled.
    // "My name and my dog's name" must not resolve to just the last noun.
    function recall(uint256 tags, uint8 topic) private pure returns (uint8) {
        if (tags & (QUESTION | REMIND | RETENTION | NAMING) == 0) return Cues.UNKNOWN;
        if ((tags & YOUR_NAME != 0 || tags & (MY_NAME | YOURS) == (MY_NAME | YOURS) ||
             tags & (YOU_USE | NAME) == (YOU_USE | NAME)) &&
            tags & (PET_OWNER | SHADE | RESIDENCE | TECHNICAL | FRIEND) == 0 &&
            tags & (QUESTION | NAMING) != 0) return IDENTITY;
        bool pet = tags & PET_OWNER != 0 || tags & (SPECIES | NAME) == (SPECIES | NAME);
        bool person = tags & (NAME | OWN_NAME) == (NAME | OWN_NAME) ||
            (tags & NAME != 0 && tags & (CHOICE | FOR_ME) != 0 && !pet && tags & (16 | ASKS_IDENTITY) == 16);
        if (pet && tags & (EXCLUDE | NAME | 16) == (EXCLUDE | NAME | 16) && tags & PET_PRONOUN == 0)
            return ASK_NAME;
        if (tags & MULTIPLE != 0) {
            uint256 fields = tags & (CITY | FOOD | SHADE | PAST_MOOD);
            if (tags & HAD != 0) fields |= FOOD;
            if (pet) fields |= PET_OWNER;
            if (person) fields |= OWN_NAME;
            if (fields != 0 && fields & (fields - 1) != 0) return RECAP;
        }
        if (tags & (PAST_MOOD | 16 | QUESTION | THIRD_PERSON) == (PAST_MOOD | 16 | QUESTION))
            return Profile.MOOD;
        if (pet && tags & NAMING != 0 && tags & ASKS_IDENTITY == 0 && topic != ABOUT_PETS)
            return Profile.PET + 1;
        if (tags & SHADE != 0 && tags & FOOD == 0) {
            if (tags & CHOICE != 0 && tags & YOURS == 0) return Profile.PREFERENCE + 1;
            if (tags & PERSONAL == 1) return COLOR;
        }
        if (person && tags & (ASKS_IDENTITY | PET_PRONOUN | FOOD | SHADE) == 0 &&
            (tags & RETENTION == 0 || (tags & MY_NAME != 0 && topic != MEMORY))) return ASK_NAME;
        return Cues.UNKNOWN;
    }

    function classify(bytes memory text, uint256 context, bytes memory cues, Profile.Facts memory facts)
        private pure returns (uint8 topic)
    {
        uint8 previous = uint8(context) == 0 ? Cues.UNKNOWN : uint8(context) - 1;
        uint256 tags;
        int32 score;
        uint256 unfamiliar;
        (topic, tags, score, unfamiliar) = Cues.predict(cues, bytes.concat("axbos ", text, " axeos"), 5, 50, 6);
        if (tags == Cues.HEX_INPUT) return Cues.UNKNOWN;
        uint8 focus = Cues.focus(context);
        // Conjunctions occupy the last section before the continuation IDs.
        uint256 state = tags;
        if (focus != 0) state |= 1 << 240;
        if (context & (PROFILE & ~(Cues.HOOK | Cues.ALTERNATE)) != 0) state |= 1 << 241;
        if (facts.meal != 0) state |= 1 << 242;
        if (facts.pet.length != 0) state |= 1 << 243;
        if (facts.name.length != 0) state |= 1 << 244;
        uint8 decision = Cues.decide(cues, cues.length - uint8(cues[1]), state, previous);
        // Model questions share words with the technical guide. Only favor
        // the personal reading for a confident, second-person prediction.
        if (decision == Cues.UNKNOWN && score >= 85 &&
            ((topic >= LEARNING && topic <= SENSES && tags & 1 != 0) ||
             (topic == Profile.ACHIEVEMENT && tags & (16 | QUESTION) == 16)))
            decision = topic;
        if (decision == 254) return Cues.UNKNOWN;
        if (decision != Cues.UNKNOWN) {
            if (decision == MEAL_RECALL && facts.meal == 0) return NO_MEAL;
            Profile.rememberMood(facts, decision);
            return decision;
        }
        if (tags & TECHNICAL != 0 && tags & (NETWORK | DOMAIN) != 0 && topic != BALANCE && topic != ABSTAIN)
            return Cues.UNKNOWN;
        // Only explicit requests may erase the profile. A question about
        // forgetting, or a request *not* to forget, must leave it intact.
        if (tags & (ERASE | 512) != 0) {
            if (tags & (NEGATED | HYPOTHETICAL) != 0) return MEMORY;
            if (tags & (POLITE | EVERYTHING | DIRECT) == (POLITE | EVERYTHING | DIRECT)) return Profile.FORGET;
        }
        if (topic == Profile.FORGET) return tags & 512 != 0 && text[text.length-1] != "?" ? topic : MEMORY;
        if (tags & (OPTIONS | ABILITY | QUESTION | NETWORK | 2 | NAME) == (OPTIONS | ABILITY | QUESTION) &&
            tags & (PERSONA | RESIDENCE | RETENTION) == 0 && tags & (16 | REQUEST) != 0 &&
            (focus == 0 || tags & 1 != 0)) return 17;
        if (tags & (DELIGHT | SELF | QUESTION | NETWORK | ABOUT_YOU) == (DELIGHT | SELF)) {
            topic = 11;
            score = 100;
        }
        if (tags & (REAL_PET | SPECIES | 16 | NAME | QUESTION) == (REAL_PET | SPECIES | 16) &&
            unfamiliar >= 2 && text[text.length-1] == "?") return ABSTAIN;
        if (topic != 33 && tags & (REPEAT | CREATIVE | NETWORK) == REPEAT && context & Cues.HOOK != 0)
            return context >> 254 == 1 ? STORY : context >> 254 == 2 ? ENCORE : JOKE;
        if (topic == 5 && tags & (FEEL | ASKS_YOU | NETWORK | 2) == (FEEL | ASKS_YOU)) return 5;
        // "I'm so nervous about how to ..." contains a question word but is
        // a statement about the speaker, not a request for instructions.
        bool disclosure = tags & (STRONG_MOOD | 16 | NETWORK) == (STRONG_MOOD | 16) &&
            (tags & QUESTION == 0 || (tags & SELF != 0 && text[text.length - 1] != "?"));
        // "Where are they stored?" has no second-person cue, and asking
        // about their contract can carry a technical tag. Let the context
        // head interpret these only while discussing the model itself.
        bool modelContext = previous >= LEARNING && previous <= EXECUTION;
        if (modelContext || (topic != ABSTAIN && topic != 16 && (tags & (NETWORK | 2) == 0 || disclosure) &&
            (topic == Cues.UNKNOWN || score < 90 || text.length > 30 || disclosure) &&
            (tags & (PERSONAL | QUESTION) != QUESTION || tags & (NAME | ANIMAL) != 0))) {
            (uint8 candidate, uint256 support, bool contextual) = Cues.associate(cues, text, previous);
            if (modelContext && support >= 96 && candidate >= LEARNING && candidate <= EXECUTION)
                return candidate;
            // A precise statement of mood outweighs a long lead-in. Not
            // so for "do you feel ...?" or a question about a third party.
            bool mood = ((candidate >= 11 && candidate <= 14) || candidate == TIRED || candidate == 60) &&
                tags & (DISCLOSURE | THIRD_PERSON | ABOUT_YOU | QUESTION) == DISCLOSURE;
            uint256 threshold = mood ? 64 : topic == Cues.UNKNOWN || score < 70 ? (contextual ? 68 : 82) :
                score < 100 ? 110 : score < 120 ? 172 : 2 * uint256(uint32(score));
            if (candidate == 33 || candidate == 4 || candidate == BETWEEN_CALLS || candidate == 17) {
                if (tags & 1 != 0 && (topic == Cues.UNKNOWN || topic == GUIDE || (contextual ? score < 120 : score < 85)))
                    threshold = 96;
            }
            if (mood && disclosure && score >= 120 && topic != GUIDE) threshold = 300;
            if (support >= threshold && candidate != Profile.FORGET && (tags & 2 == 0 || mood) &&
                (topic != GUIDE || mood || (focus == 0 && (tags & QUESTION == 0 || unfamiliar < 3 ||
                 (contextual && support >= 240 && unfamiliar <= 4)))) &&
                (candidate != Profile.PLACE + 1 || tags & (REMIND | QUESTION | NAMING) != 0)) {
                topic = candidate;
                score = 105;
            }
        }
        if (tags & (TRAVEL | 1) == (TRAVEL | 1) &&
            (tags & ON_CHAIN != 0 || previous == 79) &&
            tags & (RETENTION | CLOCK | INTERVAL | RESIDENCE) == 0 && topic != MEMORY) return 79;
        if (!disclosure && tags & (NEW_CHAT | RETENTION | NETWORK | 2) == (NEW_CHAT | RETENTION)) return MEMORY;
        if (tags & (TALK | OPEN_UP | 16 | NETWORK | 2) == (TALK | OPEN_UP | 16) &&
            topic != ADDRESS_HELP && topic != 53) return COMFORT;
        if (tags & (CLOCK | TIMEZONE | PERSONAL) == (CLOCK | TIMEZONE) ||
            (tags & (TRANSLATION | SALUTATION) == (TRANSLATION | SALUTATION) && unfamiliar > 0))
            return Cues.UNKNOWN;
        bool asked = (previous == IDENTITY || previous == NO_NAME) && topic == Cues.UNKNOWN;
        // An outside-only word supplies no conversational evidence. It can
        // still be the proper name requested in the previous reply.
        bool proper = (tags & (1 << 103) != 0 && topic == 0) || ((unfamiliar == 1 || tags & (1 << 104) != 0) &&
            (topic == Cues.UNKNOWN || topic == 0 || tags & 2048 != 0 || previous == Profile.PET_CHAT ||
            previous == Profile.PET + 2 || tags & (ASKS_IDENTITY | 128) != 0));
        if (tags & (OWNS | ANIMAL_NOUN | QUESTION | NETWORK | 2) == (OWNS | ANIMAL_NOUN)) tags |= 128 | PET_OWNER;
        uint8 fact = Profile.capture(facts, text, tags, previous, asked, proper);
        if (fact != 0) {
            if ((fact == 27 || fact == 46) && tags & (ASKS_IDENTITY | EXCLUDE) == ASKS_IDENTITY) return FAMILIAR;
            return fact;
        }
        if (previous == JOKE || previous == ENCORE || previous == LAUGHTER) {
            if (topic != 16 && tags & MORE != 0 && tags & (HUMOR | REQUEST | NETWORK | QUESTION) != QUESTION)
                return continuation(cues, previous);
            if (tags & LAUGH != 0 && tags & (2 | QUESTION | NETWORK | RETENTION | NAME) == 0 && topic != 16)
                return LAUGHTER;
        }
        if (tags & (NETWORK | 2) == 0 && topic != ABSTAIN) {
            bool petKnown = facts.pet.length != 0 || previous == Profile.PET_CHAT || previous == Profile.PET + 2;
            if (petKnown && tags & POSSESSIVE != 0 && unfamiliar <= 1)
                return Profile.PET + 1;
            // A pronoun may inherit a slot, but an explicit new slot wins.
            if (topic == 32 && facts.favorite != 0 && tags & BARE_FAVORITE != 0) return COLOR;
            if ((previous == COLOR || facts.favorite != 0) && tags & (CHOICE | RETRIEVE | YOURS | FOOD | NAME | CITY | SPECIES | PAST_MOOD)
                == (CHOICE | RETRIEVE)) return Profile.PREFERENCE + 1;
            if (tags & THEIR_NAME != 0 && tags & (MY_NAME | OWN_NAME | SHADE | FOOD | CITY | PAST_MOOD | MINE) == 0 &&
                petKnown && (facts.pet.length != 0 || tags & SPECIES == 0)) return Profile.PET + 1;
            if (tags & (HAD | RETRIEVE) == (HAD | RETRIEVE) && tags & (NAME | PAST_MOOD | NEW_CHAT | SHADE) == 0 &&
                facts.meal != 0 && tags & (REMIND | QUESTION) != 0) return MEAL_RECALL;
            uint8 slot = recall(tags, topic);
            if (slot != Cues.UNKNOWN) topic = slot;
            if (tags & RESIDENCE != 0 && tags & QUESTION != 0 && (topic == 8 || topic == GUIDE)) return 3;
            if (tags & (ACTIVITY | REQUEST | CREATIVE) == (ACTIVITY | REQUEST) && (focus == 0 || tags & 16 != 0)) return 14;
            if (tags & (FRIEND | 1 | 16) == (FRIEND | 1 | 16) &&
                (topic == Cues.UNKNOWN || topic == MISSED) && tags & THIRD_PERSON == 0) return 10;
            if (tags & (ANECDOTE | 16 | QUESTION | INQUIRY | TECHNICAL) == (ANECDOTE | 16) &&
                unfamiliar >= 2 && (topic == Cues.UNKNOWN || topic == GUIDE) && text[text.length-1] != "?")
                return SHARED;
            if (tags & LAUGH != 0 && tags & (QUESTION | NETWORK | 2) == 0 &&
                (topic == Cues.UNKNOWN || topic == NICE || topic == LISTENING)) return LAUGHTER;
            if (topic != 21 && facts.pet.length == 0 && (tags & (PET_OWNER | QUESTION | NAMING | INQUIRY) == PET_OWNER ||
                tags & (ANIMAL_NOUN | PET_PRONOUN | NAME) == (ANIMAL_NOUN | PET_PRONOUN | NAME)))
                return Profile.PET_CHAT;
        }
        if (topic == ABSTAIN) return tags & NETWORK == 0 ? ABSTAIN : Cues.UNKNOWN;
        if (topic == BETWEEN_CALLS && tags & (INTERVAL | QUESTION | 1) == (INTERVAL | QUESTION))
            return Cues.UNKNOWN;
        if (topic == COLOR && tags & (QUESTION | PERSONAL) == QUESTION && previous != MEAL && previous != MEAL_DETAIL)
            return Cues.UNKNOWN;
        if (unfamiliar != 0 && tags & (QUESTION | INQUIRY) != 0 &&
            ((tags & TRANSLATION != 0 && topic == 16) ||
             (unfamiliar >= 3 && (topic == ABOUT_PETS || tags & (1 | NAMING | RETENTION | CREATIVE) == 0))))
            return Cues.UNKNOWN;
        // A weather forecast or advice about someone else isn't a disclosure
        // about the speaker. Don't store a mood inferred from such a question.
        if (!disclosure && tags & INQUIRY != 0 && (topic == 59 || topic == MEAL ||
            ((topic == 12 || topic == 13 || topic == TIRED) && (tags & (1024 | EXPERIENCE) == 0 ||
             (tags & QUESTION != 0 && unfamiliar >= 2))) ||
            (topic == Profile.PET + 1 && tags & (ANIMAL | NAMING) == ANIMAL))) return Cues.UNKNOWN;
        if (tags & (NETWORK | 2) == 0) {
            if (tags & MORE != 0 && previous == STORY) return STORY;
            if (tags & ANALOGY != 0 && ((previous >= IDENTITY && previous <= 9) ||
                previous == BETWEEN_CALLS || previous == WAKE)) return REFLECTION;
            if (tags & YOURS != 0 && facts.favorite != 0 && text.length <= 16) return COLOR;
            if (tags & MINE != 0) {
                if (previous == COLOR && tags & SPECIES == 0) return Profile.PREFERENCE + 1;
                if (previous == 3) return Profile.PLACE + 1;
                if (tags & (SPECIES | OF_MINE) == (SPECIES | OF_MINE) || (tags & (NAME | THEIR_NAME) == 0 &&
                    (previous == ABOUT_PETS || topic == Profile.PET + 1)))
                    return Profile.PET + 1;
                if (previous == IDENTITY || previous == FAMILIAR || tags & THEIR_NAME != 0 ||
                    (tags & (RETENTION | CHOICE | NAMING) != 0 && focus == 0 && tags & (FOOD | SHADE) == 0))
                    return facts.name.length == 0 ? NO_NAME : RECALL;
            }
            if (facts.pet.length != 0 && tags & (MY_NAME | PET_PRONOUN) == (MY_NAME | PET_PRONOUN))
                return Profile.GATHERED;
            if (topic == WALK && tags & 128 != 0) topic = Profile.PET_CHAT;
            if (topic == Profile.PET_CHAT && facts.pet.length != 0) return Profile.PET;
        }
        if (tags & (PERSONAL | QUESTION) == QUESTION && unfamiliar != 0 && !(topic == 60 && tags & FELT != 0) &&
            tags & (ANIMAL | NAMING) != (ANIMAL | NAMING)) return Cues.UNKNOWN;
        if (focus >= 128 && topic != BALANCE && topic != ADDRESS_HELP && tags & PERSONAL == 0 && (tags & DETAIL != 0 ||
            (tags & (QUESTION | INQUIRY) != 0 && tags & (NAME | SHADE | SALUTATION) == 0))) return Cues.UNKNOWN;
        if (topic == Profile.MOOD && tags & (16 | THIRD_PERSON) != 16) return Cues.UNKNOWN;
        if (tags & 2 != 0 && (topic == MEAL || topic == MEAL_RECALL)) return Cues.UNKNOWN;
        if (topic == MEAL_RECALL && facts.meal == 0) return NO_MEAL;
        if (topic == MEAL) {
            if (tags & 16 == 0 && text.length != 0 && text[text.length - 1] == "?") return ABSTAIN;
            return SHARED;
        }
        if (topic == IDENTITY) {
            if (unfamiliar >= 3 && tags & (1 | ASKS_IDENTITY) == 0) return Cues.UNKNOWN;
            if (facts.name.length != 0) return FAMILIAR;
        }
        if ((previous == 1 || previous == PAUSE || previous == 21) && topic == 1) return STILL_HERE;
        if (previous == BETWEEN_CALLS && topic == BETWEEN_CALLS) return WAKE;

        // FOLLOW_UP and GUIDE share decoder slots with WAKE and REFLECTION.
        // Resolve a handoff before selecting a decoder condition.
        bool resume = uint8(context) >= 128 || previous == THANKS || previous == NICE || previous == PAUSE || previous == 56;
        // A reply to an invitation can introduce completely new vocabulary.
        // Do not inherit the invitation across a question or a technical term.
        if (topic == GUIDE && score < 85 && (previous == WALK || previous == Profile.PET || previous == SHARED) &&
            unfamiliar != 0 && tags & (QUESTION | NETWORK | 2 | Cues.NUMBER) == 0 &&
            text.length != 0 && text[text.length - 1] != "?") return SHARED;
        if (topic == GUIDE || (focus != 0 && resume && topic == FOLLOW_UP)) return Cues.UNKNOWN;
        if (topic == RECAP) {
            // A follow-up about two names in a chapter isn't a profile request.
            if (focus != 0 && tags & (PERSONAL | RETENTION | REMIND) == 0) return Cues.UNKNOWN;
            if (facts.favorite != 0 || facts.mood != 0 || facts.place.length != 0 || facts.pet.length != 0)
                return Profile.GATHERED;
            if (facts.name.length == 0) return facts.meal == 0 ? MEMORY : MEAL_RECALL;
            return facts.meal == 0 ? RECALL : RECAP;
        }
        if (topic == FOLLOW_UP) return continuation(cues, previous);
        if (topic == ASK_NAME) return facts.name.length == 0 ? NO_NAME : RECALL;
        if (topic == 0 && facts.name.length != 0) return MEETING;

        // An answer to a social invitation needn't use words from our vocabulary.
        if ((disclosure || tags & (QUESTION | 2) == 0) && text.length > 0 && text[text.length - 1] != "?") {
            uint8 follow = continuation(cues, previous);
            if (score < 90 && unfamiliar != 0 && tags & (5 | NETWORK) == 0 && follow == SHARED) topic = Cues.UNKNOWN;
            if (topic == Cues.UNKNOWN) {
                if (previous == 0 || previous == 1 || previous == MEETING || previous == 20 || previous == STILL_HERE) return SHARED;
                if (previous == SHARED || previous == MEAL_DETAIL) return LISTENING;
                if (follow == SHARED || follow == COMFORT) return follow;
            }
            if (tags & (1024 | EXPERIENCE) != 0) Profile.rememberMood(facts, topic);
        }
        if (topic == Cues.UNKNOWN) {
            if (uint8(context) == 0 || focus != 0 || tags & 3 != 1 || unfamiliar > 1) return Cues.UNKNOWN;
            return MISSED;
        }
        return topic;
    }

    function prepare(bytes memory text, uint256 context, bytes memory cues)
        internal view returns (uint8 topic, uint256 seed, bytes[3] memory slots, uint256 next)
    {
        if (text.length > 256) revert PromptTooLong();
        Profile.Facts memory facts = Profile.decode(context);
        topic = classify(text, context, cues, facts);
        if (topic == Cues.UNKNOWN) return (topic, 0, slots, context & PROFILE);
        if (topic == MEAL || topic == MEAL_DETAIL || topic == MEAL_RECALL || topic == RECAP)
            slots[2] = Profile.meal(facts);
        if (topic == 3 || topic == 8) slots[1] = bytes(height());
        slots[0] = facts.name;
        topic = Profile.recall(facts, topic, slots);
        seed = uint256(keccak256(abi.encodePacked(block.chainid, block.number, context, text)));
        if (topic == Profile.FORGET) return (topic, seed, slots, 0);
        uint8 focus = Cues.focus(context);
        uint256 carry = focus == 0 ? seed & 127 : focus;
        uint256 hook;
        if (topic == STORY) hook = 1;
        else if (topic == JOKE) hook = 2;
        else if (topic == ENCORE) hook = 3;
        else if ((uint256(1) << topic) & KEEP_HOOK != 0) hook = context >> 254;
        next = Profile.encode(facts) | (context & Cues.ALTERNATE) | (carry << 8) | (topic + 1) | (hook << 254);
    }
}
