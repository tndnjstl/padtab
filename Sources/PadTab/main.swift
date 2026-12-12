import AppKit

// 명령줄 도우미: 이미 떠 있는 PadTab 에 명령을 보내고 끝낸다.
//   PadTab --toggle   런치패드 열기/닫기
//   PadTab --settings 설정 창 열기
//   PadTab --selftest 레이아웃 로직 자체 시험
let arguments = CommandLine.arguments

if arguments.contains("--selftest") {
    exit(SelfTest.run() ? 0 : 1)
}
if let payload = RemoteCommand.debugPayload(arguments) {
    RemoteCommand.postDebug(payload)
    exit(0)
}
if let command = RemoteCommand.fromArguments(arguments) {
    RemoteCommand.post(command)
    exit(0)
}

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.accessory)
application.run()
