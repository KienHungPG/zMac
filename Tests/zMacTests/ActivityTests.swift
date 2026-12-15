import Testing
@testable import zMac

// Tab Hệ thống: phép tính từ các bộ đếm (CPU tick, byte đĩa / mạng, thời gian CPU của app), lịch sử 60 mẫu, chữ.
// Không import Foundation (xem NowPlayingAdapterTests).

@Test func cpuPercentFromTicks() {
    // user, system, idle, nice: 30 + 10 + 0 bận trên 100 tick.
    #expect(ActivityMath.cpuPercent(prev: [100, 50, 1000, 0], now: [130, 60, 1060, 0]) == 40)
    // Lần đầu (chưa có mốc trước) hoặc không có tick nào: 0.
    #expect(ActivityMath.cpuPercent(prev: nil, now: [1, 2, 3, 4]) == 0)
    #expect(ActivityMath.cpuPercent(prev: [5, 5, 5, 5], now: [5, 5, 5, 5]) == 0)
}

@Test func appCPUCountsAllCores() {
    // 1,5 giây CPU trong 1 giây = 150% (hai nhân), như Activity Monitor.
    #expect(ActivityMath.appCPU(prevNs: 0, nowNs: 1_500_000_000, seconds: 1) == 150)
    #expect(ActivityMath.appCPU(prevNs: nil, nowNs: 5, seconds: 1) == 0)
    // Tiến trình mới cùng pid (bộ đếm lùi): 0, không âm.
    #expect(ActivityMath.appCPU(prevNs: 10, nowNs: 5, seconds: 1) == 0)
}

@Test func ratesHandleWrapAndReset() {
    #expect(ActivityMath.rate(prev: 1_000, now: 3_000, seconds: 2) == 1_000)
    #expect(ActivityMath.rate(prev: 3_000, now: 1_000, seconds: 1) == 0)
    // if_data đếm 32 bit: quay vòng về 0 sau 4 GB.
    #expect(ActivityMath.delta32(prev: 4_294_967_000, now: 200) == 496)
    #expect(ActivityMath.delta32(prev: 100, now: 300) == 200)
}

@Test func historyKeepsLastSixty() {
    var h: [Double] = []
    for i in 0..<70 { h = ActivityMath.push(h, Double(i), limit: 60) }
    #expect(h.count == 60)
    #expect(h.first == 10)
    #expect(h.last == 69)
}

@Test func activityLabels() {
    #expect(ActivityMath.speed(512 * 1024) == "512 KB/s")
    #expect(ActivityMath.speed(3 * 1_048_576) == "3.0 MB/s")
    #expect(ActivityMath.bytes(84 * 1_048_576) == "84 MB")
    #expect(ActivityMath.bytes(1_288_490_189) == "1.2 GB")
    // Trần đồ thị đĩa / mạng ít nhất 1 MB/s.
    #expect(ActivityMath.scale([0, 10, 20]) == 1_048_576)
    #expect(ActivityMath.scale([5_000_000]) == 5_000_000)
}
