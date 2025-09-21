// 內容同你目前檔案，變更：主畫面(mainMenu)標題上移、分數與按鈕下移

import SwiftUI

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

                // 版面重新分配：標題更靠上，分數/按鈕更靠下
                VStack(spacing: 20) {
                    // 上方留白較小，讓標題靠上
                    Spacer(minLength: 8)

                    // 標題區
                    VStack(spacing: 6) {
                        Text("拯救跳蚤")
                            .font(.system(size: 48, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.6), radius: 8, x: 0, y: 4)
                        Text("貪吃蛇小遊戲")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                            .shadow(color: .black.opacity(0.5), radius: 6, x: 0, y: 3)
                    }

                    // 大型彈性空間，把下面內容推到更靠下
                    Spacer(minLength: 350)

                    // 分數面板 + 按鈕群
                    VStack(spacing: 18) {
                        HStack {
                            Label("最高分：\(highScore)", systemImage: "trophy.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.5), radius: 4, x: 0, y: 2)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(
                            .ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(Color.white.opacity(0.25), lineWidth: 1)
                        )
                        .padding(.horizontal)

                        // 主按鈕
                        VStack(spacing: 14) {
                            Button { startNewGameWithCountdown() } label: {
                                Text("開始遊戲")
                                    .font(.system(size: 22, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 28).padding(.vertical, 14)
                                    .background(
                                        LinearGradient(colors: [Color.red, Color.orange], startPoint: .topLeading, endPoint: .bottomTrailing),
                                        in: Capsule(style: .circular)
                                    )
                                    .overlay(
                                        Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1)
                                    )
                                    .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 8)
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
                                        .ultraThinMaterial,
                                        in: Capsule(style: .circular)
                                    )
                                    .overlay(
                                        Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1)
                                    )
                                    .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 6)
                            }
                            .accessibilityLabel("遊戲說明")
                        }
                    }

                    // 底部留白較小
                    Spacer(minLength: 12)

                    Text("© 2025 Snake Game")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.8))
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
            GeometryReader { geo in
                let boardSize = computeBoardSize(in: geo.size)
                VStack(spacing: 12) {
                    header

                    ZStack {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(.thinMaterial)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16)
                                    .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                            )
                            .frame(width: boardSize.width, height: boardSize.height)

                        boardLayer
                            .frame(width: boardSize.width, height: boardSize.height)
                            .clipShape(RoundedRectangle(cornerRadius: 16))

                        if isCountingDown || showGoFlash {
                            countdownOverlay
                                .frame(width: boardSize.width, height: boardSize.height)
                                .background(Color.black.opacity(0.15))
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                                .transition(.opacity)
                        }

                        if game.isGameOver {
                            Color.black.opacity(0.15)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                                .frame(width: boardSize.width, height: boardSize.height)
                                .ignoresSafeArea(edges: .bottom)
                                .allowsHitTesting(true)

                            gameOverOverlay
                                .frame(width: boardSize.width, height: boardSize.height)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, boardPadding)

                    controls
                        .allowsHitTesting(!isCountingDown && !game.isPaused && !game.isGameOver)
                        .opacity((isCountingDown || game.isPaused || game.isGameOver) ? 0.4 : 1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 8)
                .navigationTitle("貪吃蛇")
                .toolbar {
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
                .onAppear { adaptCellSize(for: geo.size) }
                .onChange(of: geo.size) { _, newValue in adaptCellSize(for: newValue) }
                .onChange(of: game.isGameOver) { _, newValue in if newValue { updateHighScoreIfNeeded() } }
            }
        }
    }

    private var countdownOverlay: some View {
        ZStack {
            if showGoFlash {
                Text("GO!").font(.system(size: 64, weight: .heavy, design: .rounded)).foregroundStyle(.green)
            } else {
                Text("\(countdownValue)")
                    .font(.system(size: 72, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.4), radius: 8, x: 0, y: 4)
            }
        }
        .transition(.opacity)
    }

    private var boardLayer: some View {
        GeometryReader { proxy in
            let cw = proxy.size.width / CGFloat(game.columns)
            let ch = proxy.size.height / CGFloat(game.rows)
            let corner = min(cw, ch) * 0.25

            ZStack {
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
                .stroke(Color.secondary.opacity(0.12), lineWidth: 0.5)

                placed(at: game.food, cw: cw, ch: ch) {
                    Image("FoodSprite")
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: corner))
                        .shadow(color: .black.opacity(0.25), radius: 6, x: 0, y: 3)
                }

                if let item = game.shieldItem {
                    placed(at: item, cw: cw, ch: ch) {
                        Image("FleaBrew")
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: corner))
                            .shadow(color: .blue.opacity(0.35), radius: 6, x: 0, y: 3)
                    }
                }

                ForEach(game.obstacles, id: \.self) { obs in
                    placed(at: obs, cw: cw, ch: ch) {
                        RoundedRectangle(cornerRadius: corner)
                            .fill(Color.gray.opacity(0.9).gradient)
                            .shadow(color: .black.opacity(0.25), radius: 3, x: 0, y: 2)
                    }
                }

                ForEach(game.enemies) { enemy in
                    placed(at: enemy.position, cw: cw, ch: ch) {
                        Image("Lace")
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: corner))
                            .shadow(color: .purple.opacity(0.35), radius: 6, x: 0, y: 3)
                    }
                }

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
                                .shadow(color: (game.isShielded ? Color.blue : Color.black).opacity(0.35),
                                        radius: game.isShielded ? 8 : 6, x: 0, y: 3)
                        } else {
                            RoundedRectangle(cornerRadius: corner)
                                .fill(Color.red.opacity(0.9).gradient)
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

    private var controls: some View {
        HStack(spacing: 28) {
            Button { game.changeDirection(.left) } label: { controlLabel("←") }
            VStack(spacing: 18) {
                Button { game.changeDirection(.up) } label: { controlLabel("↑") }
                Button { game.changeDirection(.down) } label: { controlLabel("↓") }
            }
            Button { game.changeDirection(.right) } label: { controlLabel("→") }
        }
        .padding(.bottom, 12)
    }

    private func controlLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 22, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(.blue.gradient, in: Capsule())
            .shadow(color: .blue.opacity(0.3), radius: 8, x: 0, y: 6)
            .accessibilityLabel("方向按鈕 \(text)")
    }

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
                    Text("分數：\(game.score)").font(.title3).foregroundStyle(.secondary)
                    if highScore > 0 {
                        Text("最高分：\(highScore)").font(.footnote).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 12) {
                        Button {
                            game.reset()
                            startCountdownThenStartGame()
                        } label: {
                            Label("再玩一次", systemImage: "arrow.counterclockwise")
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(.green.gradient, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        Button {
                            isShowingMenu = true
                        } label: {
                            Label("主畫面", systemImage: "house.fill")
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(.blue.gradient, in: Capsule())
                                .foregroundStyle(.white)
                        }
                    }
                }
                .padding(24)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .shadow(radius: 10)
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
                    .tag(1)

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
                    .tag(2)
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
