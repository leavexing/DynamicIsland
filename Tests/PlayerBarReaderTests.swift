import AppKit
import ApplicationServices

enum PlayerBarReaderTests {
    typealias Field = PlayerBarReader.Field
    static func run() {
        let title = Field(role:kAXStaticTextRole, text:"演示", label:"歌名")
        let artist = Field(role:kAXStaticTextRole, text:"作者", label:"歌手")
        let pause = Field(role:kAXButtonRole, label:"暂停")
        let play = Field(role:kAXButtonRole, label:"播放")
        let next = Field(role:kAXButtonRole,label:"下一首")
        precondition(PlayerBarReader.report([play,next], client:.kuGou).playing == false)
        precondition(PlayerBarReader.report([pause,next], client:.kuGou).playing == true)
        precondition(PlayerBarReader.report([play,pause,next], client:.kuGou).playing == nil)
        precondition(PlayerBarReader.report([play], client:.kuGou).playing == nil)
        let total = Field(role:kAXStaticTextRole, text:"04:00", id:"duration")
        var slider = Field(role:kAXSliderRole, label:"音量", value:25, min:0, max:100)
        func parse(_ input:[Field]) -> NowPlayingTrack? { PlayerBarReader.report(input, client:.kuGou).track }
        precondition(parse([title,artist,total,slider,pause]) == nil)
        slider.label = "播放進度"
        let paused = parse([title,artist,total,slider,play])!
        precondition(paused.source == .playerBar(.kuGou) && !paused.isPlaying && paused.elapsed == 60 && paused.artist == "作者")
        let left = Field(role:kAXStaticTextRole, text:"01:09", x:24)
        let right = Field(role:kAXStaticTextRole, text:"04:20", x:253)
        let sample = parse([title,artist,right,left,pause])!
        precondition(sample.elapsed == 69 && sample.duration == 260 && sample.isPlaying)
        let pair = Field(role:kAXStaticTextRole, text:" 1:01:09 ／ 1:04:20 ")
        precondition(parse([title,pair])?.elapsed == 3669)
        var top = Field(role:kAXStaticTextRole,text:"示例曲目",frame:CGRect(x:65,y:10,width:85,height:18))
        let bottom = Field(role:kAXStaticTextRole,text:"示例歌手",frame:CGRect(x:65,y:31,width:70,height:16))
        precondition(parse([top,bottom,pair,pause])?.title == top.text)
        top.frame?.origin.x += 54
        precondition(parse([top,bottom,pair,pause]) == nil)
        precondition(parse([top,bottom,pair]) == nil)
        for bad in ["05:12 / 03:39","00:90 / 04:00","00:23 / --:--","00:00 / 00:00","1:75:00 / 3:05:02"] {
            precondition(parse([title,Field(role:kAXStaticTextRole,text:bad),pause]) == nil)
        }
        precondition(parse([title,slider,pause]) == nil)
        precondition(parse([Field(role:kAXTextFieldRole,text:"搜索"),pair,pause]) == nil)
        for client in MusicClient.allCases {
            func read(_ fields: [Field]) -> PlayerReport { PlayerBarReader.report(fields,client:client) }
            let unnamed = read([left,right,pause,next])
            precondition(unnamed.track == nil && unnamed.timing?.elapsed == 69 && unnamed.timing?.duration == 260)
            precondition(unnamed.playerID == client.rawValue && unnamed.playing == true)
            let timeLabel = Field(role:kAXStaticTextRole,label:"01：09 ／ 04：20")
            let details = read([title,artist,timeLabel,pause])
            precondition(details.track?.playerID == client.rawValue && details.track?.duration == 260)
            let counters = read([left,Field(role:kAXStaticTextRole,text:"-03:11")])
            precondition(counters.timing?.duration == 260 && counters.timing?.elapsed == 69)
            let indicator = Field(role:kAXProgressIndicatorRole,label:"播放进度条",detail:"62.5％")
            precondition(read([indicator]).timing?.fraction == 0.625)
            precondition(read([slider]).timing?.fraction == 0.25)
            precondition(read([slider,total]).timing?.elapsed == 60)
            let volume = Field(role:kAXSliderRole,label:"音量", id:"progress",detail:"25%",value:0.25,min:0,max:1)
            precondition(read([volume]).timing == nil)
            precondition(read([Field(role:kAXSliderRole,id:"progress",value:1.2,min:0,max:1)]).timing == nil)
            precondition(read([Field(role:kAXStaticTextRole,text:"04:40/03:01")]).timing == nil)
            precondition(read([Field(role:kAXTextFieldRole,text:"00:10 / 02:00")]).timing == nil)
        }
        print("PASS four playback bars, title-free clocks, accessibility labels, hour format, sliders, percent, remaining, invalid input and volume exclusion")
    }
}
