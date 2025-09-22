// 內容同你目前檔案，變更：主畫面(mainMenu)標題上移、分數與按鈕下移
// 同時升級主/副標視覺與「開始遊戲」交互設計
// 新增：遊戲畫面視覺升級（棋盤玻璃卡、控制按鈕玻璃、overlay一致化）
// 更新：遊戲畫面套用熔岩風格背景 GameBackground 與整體風格調整
// 更新2：主畫面主標改為靜態；遊戲畫面移除導覽標題；分數與狀態顯示提升對比可讀性

import SwiftUI
import AVFoundation

// MARK: - Game Types

enum Direction {
    case up, down, left, right

    var vector: CGPoint {
        switch self {
        case .up: return CGPoint(x: 0, y: -1)
        case .down: return CGPoint(x: 0, y: 1)
        case .left: return CGPoint(x: -1, y: 0)
        case .right: return CGPoint(x: 1, y: 0)
        }
    }

    func isOpposite(of other: Direction) -> Bool {
        switch (self, other) {
        case (.up, .down), (.down, .up), (.left, .right), (.right, .left):
            return true
        default:
            return false
        }
    }
}

struct GridPoint: Equatable, Hashable {
    var x: Int
    var y: Int

    static func + (lhs: GridPoint, rhs: GridPoint) -> GridPoint {
        GridPoint(x: lhs.x + rhs.x, y: lhs.y + rhs.y)
    }

    init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }

    init(point: CGPoint) {
        self.x = Int(point.x)
        self.y = Int(point.y)
    }
}

struct Enemy: Equatable, Hashable, Identifiable {
    var id = UUID()
    var position: GridPoint
    var direction: Direction
}

// MARK: - ViewModel

@Observable
final class SnakeGame {
    let columns: Int
    let rows: Int

    var snake: [GridPoint] = []
    var direction: Direction = .right
    var pendingDirection: Direction?
    var food: GridPoint = GridPoint(x: 5, y: 5)

    var obstacles: [GridPoint] = []
    var enemies: [Enemy] = []

    var shieldItem: GridPoint? = nil
    var isShielded: Bool = false
    var shieldExpireAt: Date? = nil
    let shieldDuration: TimeInterval = 5.0

    var score: Int = 0
    var isGameOver: Bool = false
    var isPaused: Bool = false

    private(set) var tickInterval: TimeInterval
    private let minInterval: TimeInterval = 0.12
    private let speedStep: TimeInterval = 0.005

    private var task: Task<Void, Never>?

    init(columns: Int = 20, rows: Int = 28, initialInterval: TimeInterval = 0.20) {
        self.columns = columns
        self.rows = rows
        self.tickInterval = initialInterval
        reset()
    }

    func reset() {
        task?.cancel()
        score = 0
        isGameOver = false
        isPaused = false
        tickInterval = 0.20
        direction = .right
        pendingDirection = nil

        obstacles = []
        enemies = []
        shieldItem = nil
        isShielded = false
        shieldExpireAt = nil

        let startX = columns / 2 - 1
        let startY = rows / 2
        snake = [
            GridPoint(x: startX, y: startY),
            GridPoint(x: startX + 1, y: startY),
            GridPoint(x: startX + 2, y: startY)
        ]

        placeFood()
    }

    func start() {
        task?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(tickInterval * 1_000_000_000))
                await MainActor.run {
                    if !isPaused && !isGameOver {
                        step()
                    }
                }
            }
        }
    }

    func pauseToggle() {
        isPaused.toggle()
    }

    func changeDirection(_ newDirection: Direction) {
        guard !isPaused else { return }
        let current = pendingDirection ?? direction
        guard !newDirection.isOpposite(of: current) else { return }
        pendingDirection = newDirection
    }

    private func step() {
        moveEnemies()
        updateShieldIfNeeded()

        if let pd = pendingDirection {
            direction = pd
            pendingDirection = nil
        }

        guard let head = snake.last else { return }
        let delta = GridPoint(point: direction.vector)
        let newHead = head + delta

        if newHead.x < 0 || newHead.x >= columns || newHead.y < 0 || newHead.y >= rows {
            gameOver(); return
        }

        if obstacles.contains(newHead) {
            if isShielded {
                obstacles.removeAll { $0 == newHead }
            } else {
                gameOver(); return
            }
        }

        if enemies.contains(where: { $0.position == newHead }) {
            if isShielded {
                enemies.removeAll { $0.position == newHead }
            } else {
                gameOver(); return
            }
        }

        if snake.contains(newHead) {
            gameOver(); return
        }

        snake.append(newHead)

        if let item = shieldItem, newHead == item {
            activateShield()
            shieldItem = nil
        }

        if newHead == food {
            score += 1
            if score % 3 == 0 { speedUpIfNeeded() }
            syncObstaclesToScore()
            syncEnemiesToScore()
            maybeSpawnShieldItem()
            placeFood()
        } else {
            snake.removeFirst()
        }
    }

    private func speedUpIfNeeded() {
        if tickInterval > minInterval {
            tickInterval = max(minInterval, tickInterval - speedStep)
        }
    }

    private func weightForFood(at p: GridPoint) -> Double {
        let isEdge = (p.x == 0 || p.x == columns - 1 || p.y == 0 || p.y == rows - 1)
        return isEdge ? 0.4 : 1.0
    }

    private func placeFood() {
        var candidates: [(point: GridPoint, weight: Double)] = []
        for x in 0..<columns {
            for y in 0..<rows {
                let p = GridPoint(x: x, y: y)
                if !snake.contains(p)
                    && !obstacles.contains(p)
                    && !enemies.contains(where: { $0.position == p })
                    && p != shieldItem
                {
                    let w = weightForFood(at: p)
                    if w > 0 { candidates.append((p, w)) }
                }
            }
        }
        if let spot = weightedRandom(from: candidates) {
            food = spot
        } else {
            isGameOver = true
            task?.cancel()
        }
    }

    private func weightedRandom(from items: [(point: GridPoint, weight: Double)]) -> GridPoint? {
        let total = items.reduce(0.0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var r = Double.random(in: 0..<total)
        for item in items {
            r -= item.weight
            if r <= 0 { return item.point }
        }
        return items.last?.point
    }

    private func targetObstacleCount(for score: Int) -> Int {
        switch score {
        case 0..<5: return 0
        case 5..<10: return 1
        case 10..<15: return 2
        case 15..<20: return 3
        default: return 4
        }
    }

    private func syncObstaclesToScore() {
        let target = targetObstacleCount(for: score)
        if obstacles.count < target {
            let need = target - obstacles.count
            for _ in 0..<need {
                if let p = randomEmptyCell(avoid: []) { obstacles.append(p) }
            }
        } else if obstacles.count > target {
            obstacles = Array(obstacles.prefix(target))
        }
        if !obstacles.isEmpty {
            var newList: [GridPoint] = []
            for _ in 0..<obstacles.count {
                if let p = randomEmptyCell(avoid: newList) { newList.append(p) }
            }
            obstacles = newList
        }
    }

    private func targetEnemyCount(for score: Int) -> Int {
        switch score {
        case 0..<8: return 0
        case 8..<14: return 1
        case 14..<20: return 2
        default: return 3
        }
    }

    private func syncEnemiesToScore() {
        let target = targetEnemyCount(for: score)
        if enemies.count < target {
            let need = target - enemies.count
            for _ in 0..<need {
                if let pos = randomEmptyCell(avoid: obstacles) {
                    let dir: Direction = Bool.random() ? .left : .up
                    enemies.append(Enemy(position: pos, direction: dir))
                }
            }
        } else if enemies.count > target {
            enemies = Array(enemies.prefix(target))
        }
    }

    private func moveEnemies() {
        guard !enemies.isEmpty else { return }
        for i in enemies.indices {
            var enemy = enemies[i]
            let delta = GridPoint(point: enemy.direction.vector)
            var next = enemy.position + delta
            var dir = enemy.direction

            if next.x < 0 || next.x >= columns {
                dir = (dir == .left) ? .right : (dir == .right ? .left : dir)
                next = enemy.position + GridPoint(point: dir.vector)
            }
            if next.y < 0 || next.y >= rows {
                dir = (dir == .up) ? .down : (dir == .down ? .up : dir)
                next = enemy.position + GridPoint(point: dir.vector)
            }

            if obstacles.contains(next) {
                switch dir {
                case .left: dir = .right
                case .right: dir = .left
                case .up: dir = .down
                case .down: dir = .up
                }
                next = enemy.position + GridPoint(point: dir.vector)
                if next.x < 0 { next.x = 0 }
                if next.x >= columns { next.x = columns - 1 }
                if next.y < 0 { next.y = 0 }
                if next.y >= rows { next.y = rows - 1 }
            }

            enemy.position = next
            enemy.direction = dir
            enemies[i] = enemy
        }
    }

    private func maybeSpawnShieldItem() {
        guard score >= 7 else { return }
        guard shieldItem == nil else { return }
        if Double.random(in: 0...1) < 0.12 {
            shieldItem = randomEmptyCell(avoid: [])
        }
    }

    private func activateShield() {
        isShielded = true
        shieldExpireAt = Date().addingTimeInterval(shieldDuration)
    }

    private func updateShieldIfNeeded() {
        if isShielded, let expire = shieldExpireAt, Date() >= expire {
            isShielded = false
            shieldExpireAt = nil
        }
    }

    private func randomEmptyCell(avoid extra: [GridPoint]) -> GridPoint? {
        var candidates: [GridPoint] = []
        for x in 0..<columns {
            for y in 0..<rows {
                let p = GridPoint(x: x, y: y)
                if !snake.contains(p)
                    && p != food
                    && !obstacles.contains(p)
                    && !extra.contains(p)
                    && !enemies.contains(where: { $0.position == p })
                    && p != shieldItem
                {
                    candidates.append(p)
                }
            }
        }
        return candidates.randomElement()
    }

    private func gameOver() {
        isGameOver = true
        task?.cancel()
    }

    deinit { task?.cancel() }
}

// MARK: - ContentView

struct ContentView: View {
    @State private var isShowingMenu: Bool = true
    @AppStorage("HighScore") private var highScore: Int = 0

    @State private var isCountingDown: Bool = false
    @State private var countdownValue: Int = 3
    @State private var showGoFlash: Bool = false

    @State private var game = SnakeGame()
    @State private var cellSize: CGFloat = 16
    @State private var boardPadding: CGFloat = 12

    @State private var isShowingHowToPlay: Bool = false

    // 主畫面標題（改為靜態）
    @State private var startHover: Bool = false
    @State private var startPressed: Bool = false

    // Ember animation
    @State private var emberDrift: Bool = false

    var body: some View {
        Group {
            if isShowingMenu {
                mainMenu
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                gameScreen
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: isShowingMenu)
    }

    private var mainMenu: some View {
        NavigationStack {
            ZStack {
                Image("MainBackground")
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.55),
                        Color.black.opacity(0.30),
                        Color.black.opacity(0.65)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                VStack(spacing: 20) {
                    Spacer(minLength: 8)

                    // 標題區（靜態）
                    VStack(spacing: 10) {
                        Text("拯救跳蚤")
                            .font(.system(size: 52, weight: .black, design: .rounded))
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [
                                        Color(red: 1.0, green: 0.36, blue: 0.36),
                                        Color.orange,
                                        Color.yellow
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .shadow(color: .black.opacity(0.35), radius: 10, x: 0, y: 6)

                        Text("貪吃蛇小遊戲")
                            .font(.system(.title3, design: .rounded).weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .shadow(color: .black.opacity(0.45), radius: 8, x: 0, y: 4)
                    }
                    .padding(.top, 6)

                    Spacer(minLength: 340)

                    // 分數面板 + 按鈕群
                    VStack(spacing: 18) {
                        HStack {
                            Label {
                                Text("最高分：\(highScore)")
                                    .font(.title3.weight(.semibold))
                            } icon: {
                                Image(systemName: "trophy.fill")
                                    .symbolRenderingMode(.palette)
                                    .foregroundStyle(.yellow, .orange)
                            }
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 6, x: 0, y: 3)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(.ultraThinMaterial)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16)
                                        .stroke(.white.opacity(0.18), lineWidth: 1)
                                )
                        )
                        .padding(.horizontal)

                        VStack(spacing: 14) {
                            Button {
                                startNewGameWithCountdown()
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 18, weight: .heavy))
                                    Text("開始遊戲")
                                        .font(.system(size: 22, weight: .bold, design: .rounded))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 30).padding(.vertical, 16)
                                .background(
                                    ZStack {
                                        LinearGradient(
                                            colors: [
                                                Color(red: 1.0, green: 0.36, blue: 0.36),
                                                Color.orange,
                                                Color(red: 1.0, green: 0.76, blue: 0.2)
                                            ],
                                            startPoint: startPressed ? .bottomTrailing : .topLeading,
                                            endPoint: startPressed ? .topLeading : .bottomTrailing
                                        )
                                        .hueRotation(.degrees(startHover ? 12 : 0))
                                        .animation(.easeInOut(duration: 0.9), value: startHover)

                                        LinearGradient(
                                            gradient: Gradient(stops: [
                                                .init(color: .white.opacity(0.0), location: 0.0),
                                                .init(color: .white.opacity(0.35), location: 0.45),
                                                .init(color: .white.opacity(0.0), location: 0.9),
                                            ]),
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                        .blendMode(.screen)
                                        .mask(
                                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                                .fill(.white)
                                        )
                                        .offset(x: startHover ? 80 : -80)
                                        .animation(.easeInOut(duration: 1.4).repeatForever(autoreverses: false), value: startHover)
                                    }
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18)
                                        .stroke(Color.white.opacity(0.35), lineWidth: 1)
                                )
                                .shadow(color: .black.opacity(0.45), radius: 16, x: 0, y: 10)
                                .scaleEffect(startPressed ? 0.97 : (startHover ? 1.02 : 1.0))
                                .rotation3DEffect(.degrees(startHover ? 4 : 0), axis: (x: 0, y: 1, z: 0))
                                .animation(.spring(response: 0.35, dampingFraction: 0.8), value: startPressed)
                            }
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { _ in startPressed = true }
                                    .onEnded { _ in startPressed = false }
                            )
                            .onHover { hovering in
                                #if os(macOS)
                                startHover = hovering
                                #else
                                startHover = hovering
                                #endif
                            }
                            .accessibilityLabel("開始遊戲")

                            Button {
                                isShowingHowToPlay = true
                            } label: {
                                Label("遊戲說明", systemImage: "questionmark.circle.fill")
                                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 20).padding(.vertical, 10)
                                    .background(
                                        Capsule(style: .circular)
                                            .fill(.ultraThinMaterial)
                                            .overlay(Capsule().stroke(.white.opacity(0.28), lineWidth: 1))
                                    )
                                    .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 6)
                            }
                            .accessibilityLabel("遊戲說明")
                        }
                    }

                    Spacer(minLength: 12)

                    Text("© 2025 Snake Game • Have fun!")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.bottom, 8)
                }
                .padding(.horizontal)
            }
            .navigationBarHidden(true)
        }
        .sheet(isPresented: $isShowingHowToPlay) {
            HowToPlayView()
        }
    }

    private var gameScreen: some View {
        NavigationStack {
            ZStack {
                // 熔岩主背景
                Image("GameBackground")
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()

                // 深色邊緣與熱暈，提升可讀性
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.55),
                        Color.black.opacity(0.15),
                        Color.black.opacity(0.70)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                // 熱浪暈光
                RadialGradient(
                    colors: [
                        Color(red: 1.0, green: 0.45, blue: 0.1).opacity(0.20),
                        .clear
                    ],
                    center: .bottom,
                    startRadius: 20,
                    endRadius: 600
                )
                .blendMode(.screen)
                .ignoresSafeArea()

                GeometryReader { geo in
                    let boardSize = computeBoardSize(in: geo.size)
                    VStack(spacing: 14) {
                        headerLava // 高對比分數與狀態

                        ZStack {
                            // 外框：玄武岩玻璃
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.black.opacity(0.55),
                                            Color.black.opacity(0.35)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                                        .stroke(
                                            LinearGradient(
                                                colors: [
                                                    Color.white.opacity(0.10),
                                                    Color.orange.opacity(0.25)
                                                ],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ),
                                            lineWidth: 1
                                        )
                                )
                                .shadow(color: .black.opacity(0.45), radius: 20, x: 0, y: 12)
                                .frame(width: boardSize.width, height: boardSize.height)
                                .overlay(
                                    // 內緣熔岩光
                                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                                        .stroke(Color(red: 1.0, green: 0.35, blue: 0.1).opacity(0.22), lineWidth: 3)
                                        .blur(radius: 8)
                                        .opacity(0.8)
                                )

                            // 低層漂浮火星
                            emberLayer(intensity: 0.35)
                                .frame(width: boardSize.width, height: boardSize.height)
                                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                                .allowsHitTesting(false)

                            // 棋盤內容
                            boardLayerLava
                                .frame(width: boardSize.width, height: boardSize.height)
                                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                                .overlay(
                                    // 內陰影
                                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                                        .strokeBorder(Color.black.opacity(0.25), lineWidth: 1)
                                        .blendMode(.multiply)
                                )

                            if isCountingDown || showGoFlash {
                                countdownOverlay
                                    .frame(width: boardSize.width, height: boardSize.height)
                                    .background(Color.black.opacity(0.18))
                                    .clipShape(RoundedRectangle(cornerRadius: 22))
                                    .transition(.opacity)
                            }

                            if game.isGameOver {
                                Color.black.opacity(0.18)
                                    .clipShape(RoundedRectangle(cornerRadius: 22))
                                    .frame(width: boardSize.width, height: boardSize.height)
                                    .allowsHitTesting(true)

                                gameOverOverlay
                                    .frame(width: boardSize.width, height: boardSize.height)
                                    .clipShape(RoundedRectangle(cornerRadius: 22))
                                    .transition(.opacity)
                            }
                        }
                        .padding(.horizontal, boardPadding)

                        controlsLava
                            .allowsHitTesting(!isCountingDown && !game.isPaused && !game.isGameOver)
                            .opacity((isCountingDown || game.isPaused || game.isGameOver) ? 0.45 : 1)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, 8)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        // 注意：不顯示導覽標題，僅保留按鈕
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                isShowingMenu = true
                                game.pauseToggle()
                            } label: { Label("主畫面", systemImage: "chevron.left") }
                            .disabled(isCountingDown)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { game.pauseToggle() } label: {
                                Image(systemName: game.isPaused ? "play.fill" : "pause.fill")
                            }
                            .disabled(game.isGameOver || isCountingDown)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                game.reset()
                                startCountdownThenStartGame()
                            } label: { Image(systemName: "arrow.counterclockwise") }
                            .disabled(isCountingDown)
                        }
                    }
                    // 移除導航標題文字
                    .navigationBarTitle("", displayMode: .inline)
                    .onAppear {
                        adaptCellSize(for: geo.size)
                        withAnimation(.linear(duration: 7).repeatForever(autoreverses: true)) {
                            emberDrift.toggle()
                        }
                    }
                    .onChange(of: geo.size) { _, newValue in adaptCellSize(for: newValue) }
                    .onChange(of: game.isGameOver) { _, newValue in if newValue { updateHighScoreIfNeeded() } }
                }
            }
        }
    }

    // Header：熔岩風玻璃（高對比）
    private var headerLava: some View {
        HStack(spacing: 12) {
            Label {
                Text("分數 \(game.score)")
                    .font(.system(.title3, design: .rounded).weight(.bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 8, x: 0, y: 2)
            } icon: {
                Image(systemName: "flame.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.yellow, .red)
            }

            Spacer()

            Group {
                if game.isShielded {
                    Label("無敵中", systemImage: "bolt.shield.fill")
                        .foregroundStyle(.yellow)
                } else if game.isPaused {
                    Label("暫停中", systemImage: "pause.fill")
                        .foregroundStyle(.white)
                } else if game.isGameOver {
                    Label("遊戲結束", systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                }
            }
            .font(.subheadline.weight(.bold))
            .shadow(color: .black.opacity(0.9), radius: 8, x: 0, y: 2)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(
            // 深色+亮邊框，提升對比
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.black.opacity(0.75), Color.black.opacity(0.55)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(
                            LinearGradient(colors: [.orange.opacity(0.5), .white.opacity(0.15)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1.2
                        )
                )
                .shadow(color: .black.opacity(0.8), radius: 14, x: 0, y: 10)
        )
        .padding(.horizontal)
    }

    private var countdownOverlay: some View {
        ZStack {
            if showGoFlash {
                Text("GO!")
                    .font(.system(size: 66, weight: .black, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.yellow, .orange], startPoint: .top, endPoint: .bottom))
                    .shadow(color: .black.opacity(0.5), radius: 10, x: 0, y: 6)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Text("\(countdownValue)")
                    .font(.system(size: 76, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.4), radius: 8, x: 0, y: 4)
                    .transition(.opacity)
            }
        }
        .transition(.opacity)
    }

    // 熔岩版棋盤
    private var boardLayerLava: some View {
        GeometryReader { proxy in
            let cw = proxy.size.width / CGFloat(game.columns)
            let ch = proxy.size.height / CGFloat(game.rows)
            let corner = min(cw, ch) * 0.25

            ZStack {
                // 柔和格線（暖色）
                Path { path in
                    if game.columns > 1 {
                        for i in 1..<game.columns {
                            let x = CGFloat(i) * cw
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(x: x, y: proxy.size.height))
                        }
                    }
                    if game.rows > 1 {
                        for j in 1..<game.rows {
                            let y = CGFloat(j) * ch
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: proxy.size.width, y: y))
                        }
                    }
                }
                .stroke(Color.orange.opacity(0.18), lineWidth: 0.8)
                .blendMode(.screen)

                // 食物
                placed(at: game.food, cw: cw, ch: ch) {
                    Image("FoodSprite")
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: corner))
                        .shadow(color: Color.orange.opacity(0.5), radius: 8, x: 0, y: 3)
                }

                // 無敵道具
                if let item = game.shieldItem {
                    placed(at: item, cw: cw, ch: ch) {
                        Image("FleaBrew")
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: corner))
                            .shadow(color: .yellow.opacity(0.5), radius: 8, x: 0, y: 3)
                    }
                }

                // 障礙
                ForEach(game.obstacles, id: \.self) { obs in
                    placed(at: obs, cw: cw, ch: ch) {
                        Image("Pharlid")
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: corner))
                            .overlay(
                                RoundedRectangle(cornerRadius: corner)
                                    .stroke(Color.orange.opacity(0.25), lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.35), radius: 7, x: 0, y: 3)
                    }
                }

                // 敵人
                ForEach(game.enemies) { enemy in
                    placed(at: enemy.position, cw: cw, ch: ch) {
                        Image("Lace")
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: corner))
                            .shadow(color: .red.opacity(0.45), radius: 8, x: 0, y: 3)
                    }
                }

                // 蛇
                ForEach(Array(game.snake.enumerated()), id: \.offset) { index, point in
                    let isHead = index == game.snake.count - 1
                    placed(at: point, cw: cw, ch: ch) {
                        if isHead {
                            Image("hornet")
                                .resizable()
                                .scaledToFill()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: corner))
                                .shadow(color: (game.isShielded ? Color.yellow : Color.black).opacity(0.5),
                                        radius: game.isShielded ? 10 : 7, x: 0, y: 3)
                                .overlay(
                                    RoundedRectangle(cornerRadius: corner)
                                        .stroke(Color.yellow.opacity(game.isShielded ? 0.5 : 0.0), lineWidth: 2)
                                        .blur(radius: 2)
                                )
                        } else {
                            RoundedRectangle(cornerRadius: corner)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.9, green: 0.1, blue: 0.1),
                                            Color(red: 1.0, green: 0.45, blue: 0.1)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .shadow(color: Color.red.opacity(0.35), radius: 6, x: 0, y: 3)
                        }
                    }
                }
            }
        }
    }

    private func placed<Content: View>(at point: GridPoint, cw: CGFloat, ch: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        let x = CGFloat(point.x) * cw
        let y = CGFloat(point.y) * ch
        return ZStack { content() }
            .frame(width: cw, height: ch)
            .position(x: x + cw / 2, y: y + ch / 2)
    }

    // 熔岩風控制膠囊
    private var controlsLava: some View {
        HStack(spacing: 28) {
            Button { game.changeDirection(.left) } label: { controlLabelLava("←") }
            VStack(spacing: 18) {
                Button { game.changeDirection(.up) } label: { controlLabelLava("↑") }
                Button { game.changeDirection(.down) } label: { controlLabelLava("↓") }
            }
            Button { game.changeDirection(.right) } label: { controlLabelLava("→") }
        }
        .padding(.bottom, 12)
    }

    private func controlLabelLava(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 22, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(
                Capsule(style: .circular)
                    .fill(
                        LinearGradient(
                            colors: [Color.black.opacity(0.6), Color.black.opacity(0.35)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        Capsule()
                            .stroke(
                                LinearGradient(colors: [.orange.opacity(0.4), .white.opacity(0.12)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                                lineWidth: 1
                            )
                    )
            )
            .shadow(color: .black.opacity(0.45), radius: 10, x: 0, y: 8)
            .accessibilityLabel("方向按鈕 \(text)")
    }

    // 舊 header（保留但未使用）
    private var header: some View {
        HStack {
            Label("分數 \(game.score)", systemImage: "trophy.fill")
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .foregroundStyle(.primary)
            Spacer()
            if game.isShielded {
                Text("無敵中").font(.subheadline).foregroundStyle(.blue)
            } else if game.isPaused {
                Text("暫停中").font(.subheadline).foregroundStyle(.secondary)
            } else if game.isGameOver {
                Text("遊戲結束").font(.subheadline).foregroundStyle(.red)
            }
        }
        .padding(.horizontal)
    }

    private var gameOverOverlay: some View {
        Group {
            if game.isGameOver {
                VStack(spacing: 14) {
                    Text("遊戲結束").font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("分數：\(game.score)").font(.title3).foregroundStyle(.white.opacity(0.85))
                    if highScore > 0 {
                        Text("最高分：\(highScore)").font(.footnote).foregroundStyle(.white.opacity(0.75))
                    }
                    HStack(spacing: 12) {
                        Button {
                            game.reset()
                            startCountdownThenStartGame()
                        } label: {
                            Label("再玩一次", systemImage: "arrow.counterclockwise")
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(
                                    LinearGradient(colors: [.orange, .red], startPoint: .top, endPoint: .bottom),
                                    in: Capsule()
                                )
                                .foregroundStyle(.white)
                        }
                        Button {
                            isShowingMenu = true
                        } label: {
                            Label("主畫面", systemImage: "house.fill")
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(
                                    LinearGradient(colors: [.gray.opacity(0.6), .black.opacity(0.7)],
                                                   startPoint: .top, endPoint: .bottom),
                                    in: Capsule()
                                )
                                .foregroundStyle(.white)
                        }
                    }
                }
                .padding(24)
                .background(
                    LinearGradient(colors: [Color.black.opacity(0.7), Color.black.opacity(0.5)],
                                   startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 16)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(LinearGradient(colors: [.orange.opacity(0.35), .white.opacity(0.12)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.6), radius: 14, x: 0, y: 8)
            }
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: game.isGameOver)
    }

    private func computeBoardSize(in size: CGSize) -> CGSize {
        let w = size.width - 24
        let h = size.height * 0.8
        let cellW = floor(w / CGFloat(game.columns))
        let cellH = floor(h / CGFloat(game.rows))
        let cell = max(14, min(cellW, cellH))
        cellSize = cell
        let boardW = cell * CGFloat(game.columns)
        let boardH = cell * CGFloat(game.rows)
        return CGSize(width: boardW, height: boardH)
    }

    private func adaptCellSize(for size: CGSize) {
        _ = computeBoardSize(in: size)
        boardPadding = max(8, min(20, cellSize * 0.6))
    }

    private func startNewGameWithCountdown() {
        game = SnakeGame()
        isShowingMenu = false
        startHover = false
        startPressed = false
        startCountdownThenStartGame()
    }

    private func startCountdownThenStartGame() {
        isCountingDown = true
        showGoFlash = false
        countdownValue = 3

        Task { @MainActor in
            for i in stride(from: 3, through: 1, by: -1) {
                countdownValue = i
                try? await Task.sleep(for: .seconds(1))
            }
            showGoFlash = true
            isCountingDown = false
            game.start()
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(.easeOut(duration: 0.2)) { showGoFlash = false }
        }
    }

    private func updateHighScoreIfNeeded() {
        if game.score > highScore { highScore = game.score }
    }

    // MARK: - Ember Layer
    private func emberLayer(intensity: CGFloat) -> some View {
        TimelineView(.animation) { _ in
            Canvas { context, size in
                let count = Int(80 * intensity)
                for i in 0..<count {
                    var rng = SystemRandomNumberGenerator()
                    let baseX = CGFloat(i) / CGFloat(max(1, count)) * size.width
                    let drift = sin((CGFloat(i) * 0.7) + (emberDrift ? 1.0 : 0.0)) * 12
                    let x = baseX + drift
                    let y = size.height * CGFloat.random(in: 0.1...0.95, using: &rng)
                    let r = CGFloat.random(in: 0.6...1.6, using: &rng)
                    let alpha = Double.random(in: 0.15...0.5, using: &rng)
                    let rect = CGRect(x: x, y: y, width: r, height: r)
                    context.fill(
                        Path(ellipseIn: rect),
                        with: .radialGradient(
                            .init(colors: [Color.orange.opacity(alpha), .clear]),
                            center: CGPoint(x: x, y: y),
                            startRadius: 0,
                            endRadius: 6
                        )
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .opacity(0.9)
        .blendMode(.screen)
    }
}

// MARK: - How To Play Sheet（保持你前面版本的三頁白底樣式）
private struct HowToPlayView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Int = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("基本操作")
                        .font(.headline)
                    Label("使用螢幕方向鍵移動", systemImage: "keyboard")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)

                TabView(selection: $selection) {
                    VStack(spacing: 16) {
                        Spacer(minLength: 8)
                        Image("FoodSprite")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 72, height: 72)
                            .padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                        Text("跳蚤").font(.title2.weight(.bold))
                        Text("抓住跳蚤獲得分數，抓得越多，速度越快！")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Spacer()
                    }
                    .padding()
                    .tag(0)

                    // 新增頁面：靜態障礙 Pharlid
                    VStack(spacing: 16) {
                        Spacer(minLength: 8)
                        Image("Pharlid")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 72, height: 72)
                            .padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                        Text("法里德跳蛛").font(.title2.weight(.bold))
                        Text("靜態障礙，會阻擋去路。")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Spacer()
                    }
                    .padding()
                    .tag(1)

                    VStack(spacing: 16) {
                        Spacer(minLength: 8)
                        Image("Lace")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 72, height: 72)
                            .padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                        Text("蕾絲").font(.title2.weight(.bold))
                        Text("蕾絲會移動，碰到會遊戲結束。請避開它們！")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Spacer()
                    }
                    .padding()
                    .tag(2)

                    VStack(spacing: 16) {
                        Spacer(minLength: 8)
                        Image("FleaBrew")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 72, height: 72)
                            .padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
                        Text("跳蚤蜜釀").font(.title2.weight(.bold))
                        Text("拾取後短時間無敵，可穿越障礙與敵人。")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                        Spacer()
                    }
                    .padding()
                    .tag(3)
                }
                .tabViewStyle(.page(indexDisplayMode: .automatic))
                .indexViewStyle(.page(backgroundDisplayMode: .always))
                .frame(maxWidth: .infinity, maxHeight: 360)
                .padding(.bottom, 8)
            }
            .navigationTitle("遊戲說明")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("關閉") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

#Preview { ContentView() }
