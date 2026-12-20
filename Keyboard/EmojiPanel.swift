import UIKit

// The search query exists only inside this view and the board. Never put it
// in the host's text field, in preferences or in the correction meter.
final class EmojiPanel: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
  private struct Item {
    let glyph: String
    let name: String
    let variants: [String]
    let terms: String
  }
  private static let groups: [[Item]] = {
    let terms = EnglishData.pairs("emoji_search")
    var sections = [[Item]]()
    var map = [String: Item]()
    for line in EnglishData.lines("emoji_catalog") {
      if line.hasPrefix("@") {
        sections.append([])
        continue
      }
      let fields = line.split(separator: "\t")
      guard fields.count >= 2, !sections.isEmpty else { continue }
      let glyph = String(fields[0])
      let item = Item(
        glyph: glyph, name: String(fields[1]),
        variants: fields.count == 3 ? fields[2].split(separator: " ").map(String.init) : [],
        terms: String(fields[1]) + " " + (terms[glyph] ?? ""))
      sections[sections.count - 1].append(item)
      map[glyph] = item
    }
    let starters = EnglishData.lines("emoji_starters").compactMap { map[String($0)] }
    return [starters] + sections
  }()
  private static var recent = [Item]()
  private var items = [Item]()
  private var index = 0
  private var query: String?
  var insert: ((String) -> Void)?
  private let categories = UIStackView()
  private let label = UILabel()
  private let layout = UICollectionViewFlowLayout()
  private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = UIColor {
      $0.userInterfaceStyle == .dark
        ? UIColor(white: 0.13, alpha: 1) : UIColor(red: 0.89, green: 0.9, blue: 0.92, alpha: 1)
    }
    categories.distribution = .fillEqually
    addSubview(categories)
    let titles = [
      "Recent", "People", "Nature", "Food", "Activity", "Travel", "Objects", "Symbols", "Flags",
    ]
    for (i, icon) in [
      "clock", "face.smiling", "leaf", "fork.knife", "soccerball", "car", "lightbulb", "heart",
      "flag",
    ].enumerated() {
      let b = UIButton(type: .system)
      b.accessibilityLabel = titles[i]
      b.setImage(UIImage(systemName: icon), for: .normal)
      b.addAction(UIAction { [weak self] _ in self?.browse(i) }, for: .touchUpInside)
      categories.addArrangedSubview(b)
    }
    addSubview(label)
    label.font = .systemFont(ofSize: 14, weight: .medium)
    label.lineBreakMode = .byTruncatingHead
    label.textAlignment = .center
    layout.scrollDirection = .horizontal
    layout.minimumLineSpacing = 0
    layout.minimumInteritemSpacing = 0
    grid.backgroundColor = .clear
    grid.showsHorizontalScrollIndicator = false
    grid.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "glyph")
    grid.dataSource = self
    grid.delegate = self
    grid.delaysContentTouches = false
    addSubview(grid)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() {
    super.layoutSubviews()
    let bar = query == nil ? min(bounds.height * 0.23, 44) : 0
    let headerWidth = bounds.width
    let inset: CGFloat = query == nil ? 0 : min(100, bounds.width * 0.30)
    label.frame = CGRect(x: 3, y: 0, width: max(0, inset - 6), height: bounds.height)
    categories.frame = CGRect(x: 0, y: 0, width: headerWidth, height: bar)
    let h = max(1, bounds.height - bar)
    layout.itemSize = CGSize(
      width: min(53, max(36, bounds.width / 10)), height: floor(h / (query == nil ? 3 : 1)))
    grid.frame = CGRect(
      x: inset, y: bar, width: max(0, (query == nil ? bounds.width : headerWidth) - inset),
      height: h)
  }
  func browse(_ group: Int = 0) {
    guard Self.groups.indices.contains(group) else { return }
    query = nil
    label.isHidden = true
    categories.isHidden = false
    index = group
    items = Self.groups[group]
    if group == 0 {
      let used = Set(Self.recent.map(\.glyph))
      items = Self.recent + items.filter { !used.contains($0.glyph) }
    }
    for (i, b) in categories.arrangedSubviews.enumerated() {
      b.tintColor = i == group ? .systemTeal : .secondaryLabel
    }
    reload()
  }
  func find(_ text: String) {
    query = text
    categories.isHidden = true
    label.isHidden = false
    label.text = text.isEmpty ? "Search" : text
    let tokens = text.lowercased().split(separator: " ")
    items =
      tokens.isEmpty
      ? Self.groups[0]
      : Self.groups.dropFirst().flatMap { $0 }.filter { item in
        tokens.allSatisfy { item.terms.contains($0) }
      }
    if items.isEmpty { label.text = text + " · 0" }
    reload()
  }
  private func reload() {
    setNeedsLayout()
    grid.reloadData()
    grid.contentOffset = .zero
  }
  private func pick(_ item: Item, _ variant: String? = nil) {
    let value = variant ?? item.glyph
    Self.recent.removeAll { $0.glyph == value }
    Self.recent.insert(
      Item(glyph: value, name: item.name, variants: item.variants, terms: item.terms), at: 0)
    Self.recent = Array(Self.recent.prefix(24))
    insert?(value)
  }
  func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int)
    -> Int
  { items.count }
  func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath)
    -> UICollectionViewCell
  {
    let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "glyph", for: path)
    let item = items[path.item]
    let button = (cell.contentView.subviews.first as? UIButton) ?? UIButton(type: .custom)
    button.removeTarget(nil, action: nil, for: .allEvents)
    button.frame = cell.contentView.bounds
    button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    button.setTitle(item.glyph, for: .normal)
    button.accessibilityLabel = item.name
    button.titleLabel?.font = .systemFont(ofSize: 30)
    button.titleLabel?.adjustsFontSizeToFitWidth = true
    button.menu =
      item.variants.isEmpty
      ? nil
      : UIMenu(
        children: item.variants.prefix(5).map { variant in
          UIAction(title: variant) { [weak self] _ in self?.pick(item, variant) }
        })
    button.tag = path.item
    button.addTarget(self, action: #selector(selectEmoji(_:)), for: .touchUpInside)
    cell.contentView.addSubview(button)
    return cell
  }
  @objc func selectEmoji(_ b: UIButton) {
    if items.indices.contains(b.tag) { pick(items[b.tag]) }
  }
}
