import Foundation
var failures = 0
func check(_ c: Bool, _ msg: String) { if !c { failures += 1; print("FAIL:", msg) } else { print("ok  ", msg) } }
let d = VKAPI.decoder
func dec<T: Decodable>(_ t: T.Type, _ s: String) -> T? { do { return try d.decode(T.self, from: Data(s.utf8)) } catch { print("decode error:", error); return nil } }

// groups.getById — new and old shapes
check(dec(GroupsById.self, #"{"groups":[{"id":1,"name":"Test","screen_name":"test","photo_100":"https://x/1.jpg"}],"profiles":[]}"#)?.groups.first?.screenName == "test", "groups.getById new shape")
check(dec(GroupsById.self, #"[{"id":2,"name":"Old"}]"#)?.groups.first?.id == 2, "groups.getById old array shape")

// envelope error
struct Env: Decodable { struct F: Decodable { let errorCode: Int; let errorMsg: String }; let error: F? }
check(dec(Env.self, #"{"error":{"error_code":5,"error_msg":"User authorization failed","request_params":[]}}"#)?.error?.errorCode == 5, "error envelope")

// conversations
let conv = #"""
{"count":2,"items":[{"conversation":{"peer":{"id":123,"type":"user","local_id":123},"last_message_id":10,"in_read":9,"out_read":8,"unread_count":2,"can_write":{"allowed":true}},
"last_message":{"date":1700000000,"from_id":123,"id":10,"out":0,"attachments":[{"type":"photo","photo":{"sizes":[{"type":"m","url":"https://p/m.jpg","width":130,"height":100},{"type":"x","url":"https://p/x.jpg","width":604,"height":464}]}},{"type":"weird_new_type","weird_new_type":{"a":[1,2]}}],"conversation_message_id":5,"fwd_messages":[],"important":false,"peer_id":123,"random_id":0,"text":""}},
{"conversation":{"peer":{"id":2000000001,"type":"chat"},"chat_settings":{"title":"Беседа клиентов","photo":{"photo_100":"https://c/1.jpg"}},"can_write":{"allowed":false,"reason":917}},"last_message":{"date":1700000001,"from_id":-77,"id":0,"out":1,"peer_id":2000000001,"text":"Привет","conversation_message_id":42,"reply_message":{"from_id":5,"text":"вопрос"}}}],
"profiles":[{"id":123,"first_name":"Анна","last_name":"Иванова","photo_100":"https://u/123.jpg","can_access_closed":true}],"groups":[{"id":77,"name":"G"}]}
"""#
if let r = dec(ConversationsResponse.self, conv) {
  check(r.items.count == 2, "conversations items")
  let d0 = Dialog(item: r.items[0])
  check(d0.unread == 2 && d0.awaitingReply && d0.outRead == 8, "dialog fields")
  let m0 = r.items[0].lastMessage!
  check(m0.attachments.count == 2 && m0.previewText == "[Фото и ещё 1]", "attachments + preview: \(m0.previewText)")
  check(m0.attachments[0].photo?.image(minWidth: 600)?.url == "https://p/x.jpg", "photo size pick")
  let m1 = r.items[1].lastMessage!
  check(m1.isOutgoing && m1.key == "c2000000001_42" && m1.replyMessage?.text == "вопрос", "chat message key/reply")
  check(r.items[1].conversation.chatSettings?.title == "Беседа клиентов" && r.items[1].conversation.canWrite?.allowed == false, "chat settings")
  check(PeerInfo(profile: r.profiles![0]).name == "Анна Иванова", "peer name")
}

// long poll
let lp = #"""
{"ts":"1235","updates":[
 {"group_id":77,"type":"message_new","event_id":"abc","v":"5.199","object":{"message":{"date":1700000100,"from_id":123,"id":11,"out":0,"peer_id":123,"text":"Не работает VPN","conversation_message_id":6},"client_info":{"keyboard":true}}},
 {"group_id":77,"type":"message_new","object":{"date":1700000101,"from_id":124,"id":12,"out":0,"peer_id":124,"text":"old format"}},
 {"group_id":77,"type":"message_reply","object":{"date":1700000102,"from_id":-77,"id":13,"out":1,"peer_id":123,"text":"Ответ"}},
 {"group_id":77,"type":"message_typing_state","object":{"state":"typing","from_id":123,"to_id":-77}},
 {"group_id":77,"type":"wall_post_new","object":{"id":1}}
]}
"""#
if let r = dec(LongPollResponse.self, lp) {
  check(r.ts == "1235" && r.updates?.count == 5, "lp updates/ts")
  check(r.updates?[0].message?.text == "Не работает VPN", "lp new (5.103+)")
  check(r.updates?[1].message?.text == "old format", "lp new (old)")
  check(r.updates?[2].message?.isOutgoing == true, "lp reply")
  check(r.updates?[3].typing?.fromId == 123, "lp typing")
  check(r.updates?[4].message == nil, "lp other")
}
check(dec(LongPollResponse.self, #"{"failed":1,"ts":30}"#)?.ts == "30", "lp failed int ts")
check(dec(LongPollResponse.self, #"{"failed":2}"#)?.failed == 2, "lp failed 2")
check(dec(LongPollServer.self, #"{"key":"k","server":"https://lp.vk.com/wh77","ts":"100"}"#)?.ts == "100", "lp server")
check(dec(LongPollServer.self, #"{"key":"k","server":"https://lp.vk.com/wh77","ts":100}"#)?.ts == "100", "lp server int ts")
let lps = dec(LongPollSettings.self, #"{"is_enabled":true,"api_version":"5.131","events":{"message_new":1,"message_reply":1,"wall_post_new":0}}"#)
check(lps?.receivesMessages == true && lps?.apiVersion == "5.131", "lp settings")
check(dec(LongPollSettings.self, #"{"is_enabled":0,"events":{"message_new":1}}"#)?.receivesMessages == false, "lp settings disabled")
check(dec(SendResult.self, "456")?.id == 456, "send int")
check(dec(SendResult.self, #"[{"peer_id":1,"message_id":789}]"#)?.id == 789, "send array")

// templates
let t = MessageTemplate(title: "x", text: "Здравствуйте, {имя}! Это {группа}.", inNotifications: false)
check(t.rendered(firstName: "Анна", groupName: "FurkVPN") == "Здравствуйте, Анна! Это FurkVPN.", "template render")
check(t.rendered(firstName: nil, groupName: "G") == "Здравствуйте! Это G.", "template no name: \(t.rendered(firstName: nil, groupName: "G"))")
check(MessageTemplate(title: "", text: "Hi {NAME} $1 \\", inNotifications: false).rendered(firstName: "A$1\\", groupName: nil) == "Hi A$1\\ $1 \\", "template escaping")

// group refs
check(GroupRef.path(from: "https://vk.com/club123") == "club123", "ref club url")
check(GroupRef.path(from: "vk.ru/furkvpn?w=wall") == "furkvpn", "ref alias")
check(GroupRef.path(from: "123") == "club123", "ref number")
check(GroupRef.path(from: "@public55") == "public55", "ref @")
check(GroupRef.path(from: "  ") == nil, "ref empty")
check(GroupRef.numericId(from: "https://m.vk.com/public777") == 777, "numeric id")
check(GroupRef.numericId(from: "furkvpn") == nil, "numeric alias nil")

// token scanner
let tok = "vk1.a." + String(repeating: "Ab_9-", count: 30)
check(TokenScanner.find(in: "Ваш ключ: \(tok) скопируйте") == tok, "scan new token")
let hex = String(repeating: "a1", count: 42) + "f"
check(TokenScanner.find(in: "key \(hex)") == hex, "scan old hex token")
check(TokenScanner.find(in: "vk1.a.short") == nil, "scan short")

// form encoding
let body = String(decoding: VKAPI.form(["message": "Привет & спасибо=1+"]), as: UTF8.self)
check(body == "message=%D0%9F%D1%80%D0%B8%D0%B2%D0%B5%D1%82%20%26%20%D1%81%D0%BF%D0%B0%D1%81%D0%B8%D0%B1%D0%BE%3D1%2B", "form encoding \(body)")
check(RuPlural.form(1, "a","b","c") == "a" && RuPlural.form(3, "a","b","c") == "b" && RuPlural.form(11, "a","b","c") == "c" && RuPlural.form(22,"a","b","c") == "b", "plural")
// suggester
check(Suggester.tokens("Ёлки, НЕ работает VPN!!! 4G") == ["елки","не","работает","vpn","4g"], "tokens")
check(Suggester.matches(Suggester.parse("не работ")!, in: Suggester.tokens("у меня не работает")), "phrase match")
check(!Suggester.matches(Suggester.parse("не работ")!, in: Suggester.tokens("работает, не")), "phrase order")
check(!Suggester.matches(Suggester.parse("пк")!, in: Suggester.tokens("пкм")), "short word exact")
check(Suggester.parse("~привет")?.weight == 0.3 && Suggester.parse("не работ")?.weight == 2, "weights")
let packURL = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Otvetchik/Resources/templates-furkvpn.json")
if let data = try? Data(contentsOf: packURL), let pack = try? JSONDecoder().decode(TemplatePack.self, from: data) {
    let ts = pack.messageTemplates
    check(ts.count >= 20 && ts.filter(\.inNotifications).count <= 4, "pack loads (\(ts.count))")
    func top(_ s: String) -> [String] { Suggester.suggest(for: s, in: ts, keywords: \.keywords).map(\.title) }
    let cases: [(String, String)] = [
        ("Здравствуйте, не работает впн", "Какое устройство"),
        ("оплатил, а подписка не появилась", "Баланс, а не подписка"),
        ("как добавить второй телефон?", "Добавить устройство"),
        ("на мобильном интернете ничего не грузит, белые списки", "Нужен тариф «Обходы»"),
        ("хочу отключить автопродление", "Отключить автопродление"),
        ("сколько стоит?", "Тарифы"),
        ("Привет", "Приветствие"),
        ("нет пинга ни на одном сервере в happ", "Переустановить Happ"),
    ]
    for (msg, want) in cases {
        let got = top(msg)
        check(got.first == want, "suggest «\(msg)» → \(got)")
    }
    check(top("Привет, не работает").contains("Приветствие") == false, "weak dropped when strong exists")
    check(top("ок спасибо").isEmpty, "no suggestion")
} else {
    check(false, "pack file")
}
// sha1 / keys like the server (node crypto)
check(SHA1.hex(Data("abc".utf8)) == "a9993e364706816aba3e25717850c26c9cd0d89d", "sha1 abc")
check(SHA1.hex(Data()) == "da39a3ee5e6b4b0d3255bfef95601890afd80709", "sha1 empty")
check(TemplatePack.key(for: "Какое устройство") == "263890", "pack key = server key")

// pack merge
do {
    func T(_ title: String, _ text: String, key: String?, packText: String? = nil, bell: Bool = false) -> MessageTemplate {
        MessageTemplate(title: title, text: text, inNotifications: bell, packKey: key, packText: packText ?? (key == nil ? nil : text))
    }
    let mine = T("Своё", "моё", key: nil)
    let same = T("A", "a1", key: "k1")
    let edited = T("B", "мой текст", key: "k2", packText: "b1")
    let gone = T("C", "c1", key: "k3")
    let goneEdited = T("D", "моё d", key: "k4", packText: "d1")
    let server = [T("A2", "a2", key: "k1"), T("B", "b2", key: "k2"), T("New", "n", key: "k5", bell: true)]
    let r = PackMerge.merge([mine, same, edited, gone, goneEdited], with: server, notifyLimit: 4)
    check(r.map(\.title) == ["Своё", "A2", "B", "D", "New"], "merge order \(r.map(\.title))")
    check(r[1].text == "a2" && r[1].id == same.id && r[1].packText == "a2", "merge updates untouched, keeps id")
    check(r[2].text == "мой текст" && r[2].editedLocally, "merge keeps local edit")
    check(r[3].packKey == nil && r[3].text == "моё d", "removed+edited becomes own")
    check(r[4].inNotifications, "new keeps bell")
    let bells = (0..<4).map { T("x\($0)", "x", key: "b\($0)", bell: true) }
    check(PackMerge.merge(bells, with: bells + [T("y", "y", key: "by", bell: true)], notifyLimit: 4).filter(\.inNotifications).count == 4, "bell limit")
    let old11 = [MessageTemplate(title: "Какое устройство", text: "свой", inNotifications: true), MessageTemplate(title: "Моё", text: "m", inNotifications: false)]
    let bundled = [T("Какое устройство", "исходный", key: "263890")]
    let adopted = PackMerge.adoptKeys(old11, bundled: bundled)
    check(adopted[0].packKey == "263890" && adopted[0].editedLocally && adopted[1].packKey == nil, "adopt 1.1 templates by title")
}
let packJSON = #"{"version":3,"templates":[{"key":"abc123","title":"T","text":"x","category":"Оплата","keywords":["a"],"notify":true},{"title":"Какое устройство","text":"y"}]}"#
if let pk = try? JSONDecoder().decode(TemplatePack.self, from: Data(packJSON.utf8)) {
    let ts = pk.messageTemplates
    check(ts[0].packKey == "abc123" && ts[0].category == "Оплата" && ts[1].packKey == "263890" && ts[1].packText == "y", "pack decode keys/categories")
} else { check(false, "pack decode") }
print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
