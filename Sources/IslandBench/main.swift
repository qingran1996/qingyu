import Foundation
import Engine

let args = Array(CommandLine.arguments.dropFirst())
let usage = """
IslandBench list
IslandBench overview 秒数
IslandBench host 秒数
IslandBench record 秒数 PID ADB序列号 场景 空载|前台|后台可见|遮挡|最小化 实例数
IslandBench core-record 秒数 PID ADB序列号 场景 窗口状态 实例数
IslandBench trial-record 秒数 PID ADB序列号 场景 窗口状态 实例数
IslandBench memory 2048.json 1792.json 1536.json
IslandBench refresh 60Hz初测.json 30Hz.json 60Hz复测.json
IslandBench cores 四核初测.json 两核.json 四核复测.json
IslandBench report 采样.json [更多采样.json ...]
IslandBench compare 第一组.json 第二组.json
"""
do {
    switch args.first {
    case "list":
        for (id,name) in Benchmark.processes().sorted(by: { $0.key < $1.key }) {
            print(id, name, "本机监听端口", Benchmark.listenerPorts(id).sorted())
        }
    case "overview" where args.count == 2:
        print(try Benchmark.overview(seconds: Int(args[1]) ?? 0))
    case "host" where args.count == 2:
        print(try Benchmark.record(seconds: Int(args[1]) ?? 0).path)
    case "cores" where args.count == 4:
        print(try Benchmark.coreReport(args.dropFirst().map { URL(fileURLWithPath: $0) }))
    case "memory", "refresh":
        guard args.count == 4 else { throw Issue(usage) }
        print(try Benchmark.trialReport(args.dropFirst().map { URL(fileURLWithPath: $0) },
                                        experiment: args[0] == "memory" ? .memory : .refresh))
    case "record", "core-record", "trial-record":
        guard args.count == 7 else { throw Issue(usage) }
        guard let pid = Int32(args[2]) else { throw Issue(usage) }
        print(try Benchmark.record(seconds: Int(args[1]) ?? 0, pid: pid, serial: args[3],
                                   scene: args[4], state: args[5], instances: Int(args[6]) ?? 0, coreTrial: args[0] != "record").path)
    case "report" where args.count > 1:
        print(try Benchmark.report(args.dropFirst().map { URL(fileURLWithPath: $0) }))
    case "compare" where args.count == 3:
        print(try Benchmark.compare(URL(fileURLWithPath: args[1]), URL(fileURLWithPath: args[2])))
    default: throw Issue(usage)
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
