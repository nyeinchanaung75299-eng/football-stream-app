// Source feeds mix English, Vietnamese and Chinese labels. Normalize names at
// ingestion so Admin, Viewer and the VPN-off mirrors use the same display text.
// Unknown names stay readable; never erase them or guess a different club.
const latinText = value => String(value ?? '').normalize('NFD')
  .replace(/\p{M}+/gu, '').replace(/đ/g, 'd').replace(/Đ/g, 'D')
  .replace(/\s+/g, ' ').trim();
const key = value => latinText(value).toLowerCase();

const leagueAliases = new Map([
  ['Giải bóng đá Ngoại hạng Anh', 'English Premier League'],
  ['Giải Ngoại hạng Anh', 'English Premier League'],
  ['Giải bóng đá vô địch quốc gia Đức', 'Bundesliga'],
  ['Giải bóng đá Hạng hai Đức', '2. Bundesliga'],
  ['Giải bóng đá Serie A Italia', 'Italian Serie A'],
  ['Giải bóng đá Serie B Italia', 'Italian Serie B'],
  ['Giải Bóng đá Vô địch Quốc gia Tây Ban Nha', 'Spanish La Liga'],
  // Earlier normalization translated the country but left the league prefix.
  ['Giải Bóng đá Vô địch Quốc gia Spain', 'Spanish La Liga'],
  ['Giải Bóng đá Vô địch Quốc gia Pháp', 'French Ligue 1'],
  ['Giải Ngoại hạng Thổ Nhĩ Kỳ', 'Turkish Super Lig'],
  ['Giải Bóng đá Ngoại hạng Nga', 'Russian Premier League'],
  ['Giải Bóng đá Vô địch Quốc gia Bồ Đào Nha', 'Portuguese Primeira Liga'],
  ['Giải Bóng đá Vô địch Quốc gia Hà Lan', 'Netherlands Eredivisie'],
  ['Giải Bóng đá Vô địch Quốc gia Argentina', 'Argentina Primera Division'],
  ['Giải bóng đá Hạng nhất Brasil', 'Brazil Serie A'],
  ['Giải bóng đá Hạng nhì Brasil', 'Brazil Serie B'],
  ['Giải bóng đá Hạng nhì Colombia', 'Colombia Second Division'],
  ['Giải Bóng đá Vô địch Quốc gia Phần Lan', 'Finland Veikkausliiga'],
  ['Giải vô địch quốc gia Qatar', 'Qatar Stars League'],
  ['Giải vô địch quốc gia Việt Nam', 'Vietnam V.League 1'],
  ['Giải Vô địch quốc gia Ả-rập Xê-út', 'Saudi Pro League'],
  ['Giải Vô địch Bóng đá Quốc gia Mexico', 'Mexico Liga MX'],
  ['Giải K1 Hàn Quốc', 'Korean K League 1'],
  ['Giải K2 Hàn Quốc', 'Korean K League 2'],
  ['Giải vô địch quốc gia Nhật Bản', 'Japanese J1 League'],
  ['Giải bóng đá hạng nhì Nhật Bản', 'Japanese J2 League'],
  ['Giải bóng đá Liga 1 Indonesia', 'Indonesia Liga 1'],
  ['Giải bóng đá ngoại hạng Trung Quốc', 'Chinese Super League'],
  ['Giải bóng đá Hạng nhất Trung Quốc', 'China League One'],
  ['Giải bóng đá vô địch quốc gia Scotland', 'Scottish Premiership'],
  ['Cúp bóng đá của Hiệp hội Bóng đá Úc', 'Australia Cup'],
  ['Cúp Quốc gia', 'Vietnam National Cup'],
  ['Cúp Liên đoàn Bóng đá Ai Cập', 'Egypt League Cup'],
  ['Cúp Liên đoàn Bolivia', 'Bolivia League Cup'],
  ['Cúp liên đoàn UAE', 'UAE League Cup'],
  ['Cúp Chile', 'Chile Cup'],
  ['Giao hữu Quốc tế', 'International Friendly'],
  // Common football feed competition codes.
  ['ITA D1', 'Italian Serie A'], ['ITA D2', 'Italian Serie B'],
  ['ENG PR', 'English Premier League'], ['ENG LCH', 'Championship'],
  ['SPA D1', 'Spanish La Liga'], ['GER D1', 'Bundesliga'],
  ['FRA D1', 'French Ligue 1'], ['ACL Elite', 'AFC Champions League Elite'],
  ['Giải vô địch bóng đá các quốc gia châu Âu', 'UEFA Nations League'],
].map(([from, to]) => [key(from), to]));

const teamAliases = new Map([
  ['Hàn Quốc', 'South Korea'], ['Trung Quốc', 'China'],
  ['Cộng hòa Tajikistan', 'Tajikistan'], ['Quần đảo Faroe', 'Faroe Islands'],
  ['Ấn Độ', 'India'], ['Bắc Macedonia', 'North Macedonia'],
  ['Cộng hòa Séc', 'Czechia'], ['Tây Ban Nha', 'Spain'],
  ['Thụy Sĩ', 'Switzerland'], ['Chilê', 'Chile'], ['Mỹ', 'USA'],
  ['Anh', 'England'], ['Đức', 'Germany'], ['Pháp', 'France'],
  ['Bồ Đào Nha', 'Portugal'], ['Hà Lan', 'Netherlands'],
  ['Đại học Kyoto Sangyo', 'Kyoto Sangyo University'],
  ['Thể Công - Viettel', 'The Cong - Viettel'],
  ['Hồng Lĩnh Hà Tĩnh', 'Hong Linh Ha Tinh'],
  ['Phong Phú Hà Nam', 'Phong Phu Ha Nam'], ['Hà Nội', 'Ha Noi'],
  ['Hoàng Anh Gia Lai', 'Hoang Anh Gia Lai'], ['SHB Đà Nẵng', 'SHB Da Nang'],
  ['Đông Á Thanh Hóa', 'Dong A Thanh Hoa'], ['Sông Lam Nghệ An', 'Song Lam Nghe An'],
  ['Thành phố Hồ Chí Minh', 'Ho Chi Minh City'],
  ['Diên Biên Hải Lan Giang', 'Yanbian Hailanjiang'],
  ['Zhixing Đại Liên', 'Dalian Zhixing'],
  ['Tongliangloong Trùng Khánh', 'Chongqing Tonglianglong'],
  ['Huế', 'Hue'], ['Bình Phước', 'Binh Phuoc'], ['Đồng Tháp', 'Dong Thap'],
].map(([from, to]) => [key(from), to]));

// Priority Chinese labels for the top five European leagues and 2026/27 UEFA
// league-phase clubs. Exact aliases only: no guessed club identities.
// Longest-label-first matching below prevents shorter names such as 巴黎 from
// taking precedence over 巴黎FC or 巴黎圣日耳曼.
export const priorityEuropeanAliases = [
  // Major competition label variants
  ["欧洲冠军联赛","UEFA Champions League"],
  ["欧洲冠军杯","UEFA Champions League"],
  ["欧冠联赛","UEFA Champions League"],
  ["欧冠资格赛","UEFA Champions League Qualifying"],
  ["欧洲冠军联赛资格赛","UEFA Champions League Qualifying"],
  ["欧洲足联欧洲联赛","UEFA Europa League"],
  ["欧罗巴联赛","UEFA Europa League"],
  ["欧洲联赛","UEFA Europa League"],
  ["欧联","UEFA Europa League"],
  ["欧联杯资格赛","UEFA Europa League Qualifying"],
  ["欧罗巴联赛资格赛","UEFA Europa League Qualifying"],
  ["英格兰足球超级联赛","English Premier League"],
  ["英格兰超级联赛","English Premier League"],
  ["英超联赛","English Premier League"],
  ["西班牙足球甲级联赛","Spanish La Liga"],
  ["西班牙甲级联赛","Spanish La Liga"],
  ["西甲联赛","Spanish La Liga"],
  ["德国足球甲级联赛","Bundesliga"],
  ["德国甲级联赛","Bundesliga"],
  ["德甲联赛","Bundesliga"],
  ["意大利足球甲级联赛","Italian Serie A"],
  ["意大利甲级联赛","Italian Serie A"],
  ["意甲联赛","Italian Serie A"],
  ["法国足球甲级联赛","French Ligue 1"],
  ["法国甲级联赛","French Ligue 1"],
  ["法甲联赛","French Ligue 1"],
  // Premier League additional names and regional variants
  ["曼彻斯特联队","Manchester United"],
  ["曼徹斯特聯","Manchester United"],
  ["曼彻斯特城足球俱乐部","Manchester City"],
  ["曼徹斯特城","Manchester City"],
  ["阿仙奴","Arsenal"],
  ["車路士","Chelsea"],
  ["纽卡斯尔","Newcastle United"],
  ["紐卡素","Newcastle United"],
  ["纽卡素","Newcastle United"],
  ["西汉姆联队","West Ham United"],
  ["西汉姆","West Ham United"],
  ["布莱顿霍夫","Brighton & Hove Albion"],
  ["阿士东维拉","Aston Villa"],
  ["富咸","Fulham"],
  ["诺丁汉","Nottingham Forest"],
  ["利兹联队","Leeds United"],
  ["伊普斯维奇城","Ipswich Town"],
  ["热刺队","Tottenham Hotspur"],
  // La Liga additional names and regional variants
  ["皇家馬德里","Real Madrid"],
  ["皇马","Real Madrid"],
  ["马德里体育会","Atletico Madrid"],
  ["马竞","Atletico Madrid"],
  ["馬德里競技","Atletico Madrid"],
  ["巴塞隆纳","Barcelona"],
  ["巴塞隆納","Barcelona"],
  ["巴萨","Barcelona"],
  ["FC巴塞罗那","Barcelona"],
  ["毕尔巴鄂","Athletic Bilbao"],
  ["巴列卡诺闪电","Rayo Vallecano"],
  ["赫塔费","Getafe"],
  ["加的斯","Cadiz"],
  ["莱加内斯","Leganes"],
  ["巴拉多利德","Real Valladolid"],
  ["皇家奥维耶多","Real Oviedo"],
  ["奥维耶多","Real Oviedo"],
  ["格拉纳达","Granada"],
  ["埃瓦尔","Eibar"],
  ["拉科鲁尼亚","Deportivo La Coruna"],
  // Bundesliga additional names and regional variants
  ["拜仁","Bayern Munich"],
  ["多特","Borussia Dortmund"],
  ["多蒙特","Borussia Dortmund"],
  ["莱比锡红牛","RB Leipzig"],
  ["VfB斯图加特","VfB Stuttgart"],
  ["门兴","Borussia Monchengladbach"],
  ["波鸿","VfL Bochum"],
  ["马格德堡","FC Magdeburg"],
  ["荷尔斯泰因基尔","Holstein Kiel"],
  ["基尔荷尔斯泰因","Holstein Kiel"],
  ["菲尔特","Greuther Furth"],
  ["雷根斯堡","Jahn Regensburg"],
  ["帕德伯恩","SC Paderborn 07"],
  // Serie A additional names and regional variants
  ["國際米蘭","Inter Milan"],
  ["国际米蘭","Inter Milan"],
  ["AC米蘭","AC Milan"],
  ["米兰AC","AC Milan"],
  ["尤文","Juventus"],
  ["祖雲達斯","Juventus"],
  ["拿玻里","Napoli"],
  ["卡利亚里","Cagliari"],
  ["克雷莫内塞","Cremonese"],
  ["克雷莫纳","Cremonese"],
  ["比萨","Pisa"],
  ["恩波利","Empoli"],
  ["蒙扎","Monza"],
  ["弗罗西诺内","Frosinone"],
  ["威尼斯","Venezia"],
  ["斯佩齐亚","Spezia"],
  ["巴勒莫","Palermo"],
  // Ligue 1 additional names and regional variants
  ["巴黎FC","Paris FC"],
  ["巴黎足球俱乐部","Paris FC"],
  ["巴黎圣日尔曼","Paris Saint-Germain"],
  ["巴黎聖日耳門","Paris Saint-Germain"],
  ["巴黎","Paris Saint-Germain"],
  ["昂热","Angers"],
  ["欧塞尔","Auxerre"],
  ["圣埃蒂安","Saint-Etienne"],
  ["圣艾蒂安","Saint-Etienne"],
  ["兰斯","Reims"],
  ["蒙彼利埃","Montpellier"],
  ["克莱蒙","Clermont Foot"],
  ["阿雅克肖","Ajaccio"],
  ["特鲁瓦","Troyes"],
  ["格勒诺布尔","Grenoble"],
  // 2026/27 Champions League participants beyond the five leagues
  ["拉斯克","LASK"],
  ["萨巴赫","Sabah FK"],
  ["布鲁日","Club Brugge"],
  ["布拉格斯拉维亚","Slavia Prague"],
  ["布拉格斯拉維亞","Slavia Prague"],
  ["雅典AEK","AEK Athens"],
  ["AEK雅典","AEK Athens"],
  ["博德闪耀","Bodø/Glimt"],
  ["博德格林特","Bodø/Glimt"],
  ["维京足球俱乐部","Viking FK"],
  ["布拉迪斯拉发斯洛万","Slovan Bratislava"],
  ["斯洛万布拉迪斯拉发","Slovan Bratislava"],
  ["布拉迪斯拉发","Slovan Bratislava"],
  ["顿涅茨克矿工","Shakhtar Donetsk"],
  ["顿涅茨克矿工队","Shakhtar Donetsk"],
  ["费内巴赫","Fenerbahce"],
  // 2026/27 Europa League participants beyond the five leagues
  ["安德莱赫特","Anderlecht"],
  ["安德列赫特","Anderlecht"],
  ["阿拉拉特亚美尼亚","Ararat-Armenia"],
  ["阿尔克马尔","AZ Alkmaar"],
  ["贝斯克塔斯","Besiktas"],
  ["采列","NK Celje"],
  ["费伦茨瓦罗斯","Ferencvaros"],
  ["萨格勒布迪纳摩","Dinamo Zagreb"],
  ["贝尔谢巴夏普尔","Hapoel Be'er Sheva"],
  ["贝尔谢巴工人","Hapoel Be'er Sheva"],
  ["雅盖隆尼亚","Jagiellonia Bialystok"],
  ["比亚韦斯托克雅盖隆","Jagiellonia Bialystok"],
  ["波兹南莱赫","Lech Poznan"],
  ["莱赫波兹南","Lech Poznan"],
  ["索菲亚列夫斯基","Levski Sofia"],
  ["利勒斯特罗姆","Lillestrom"],
  ["利勒斯特伦","Lillestrom"],
  ["奈梅亨","NEC Nijmegen"],
  ["尼美根","NEC Nijmegen"],
  ["OFI克里特","OFI Crete"],
  ["克里特OFI","OFI Crete"],
  ["奥林匹亚科斯","Olympiacos"],
  ["奥林匹亚克斯","Olympiacos"],
  ["奥莫尼亚","Omonia Nicosia"],
  ["尼科西亚奥莫尼亚","Omonia Nicosia"],
  ["萨尔茨堡红牛","Red Bull Salzburg"],
  ["萨尔茨堡","Red Bull Salzburg"],
  ["布拉格斯巴达","Sparta Prague"],
  ["格拉茨风暴","Sturm Graz"],
  ["圣吉罗斯联合","Union Saint-Gilloise"],
  ["圣吉罗斯","Union Saint-Gilloise"],
  ["比尔森胜利","Viktoria Plzen"],
  ["比尔森","Viktoria Plzen"],
  ["托雷恩斯","Torreense"],
  ["托伦斯","Torreense"],
];

const chineseAliases = [
  ...priorityEuropeanAliases,
  // Common clubs and competition labels verified against their established
  // English names. These are aliases, not inferred fixture/team identities.
  ['欧冠杯', 'UEFA Champions League'], ['欧冠', 'UEFA Champions League'],
  ['欧罗巴杯', 'UEFA Europa League'], ['欧联杯', 'UEFA Europa League'],
  ['欧协联', 'UEFA Conference League'], ['世俱杯', 'FIFA Club World Cup'],
  ['英联杯', 'EFL Cup'], ['英甲', 'English League One'], ['英乙', 'English League Two'],
  ['英议联', 'English National League'], ['德丙', '3. Liga'],
  ['德地区', 'German Regionalliga'], ['德青联', 'German Youth League'],
  ['西乙', 'Spanish Segunda Division'], ['西杯', 'Copa del Rey'],
  ['意乙', 'Italian Serie B'], ['意杯', 'Coppa Italia'],
  ['法乙', 'French Ligue 2'], ['法丙', 'French National'],
  ['葡超', 'Portuguese Primeira Liga'], ['葡甲', 'Portuguese Liga Portugal 2'],
  ['荷甲', 'Netherlands Eredivisie'], ['荷乙', 'Netherlands Eerste Divisie'],
  ['荷丙', 'Netherlands Tweede Divisie'], ['比甲', 'Belgian Pro League'],
  ['苏超', 'Scottish Premiership'], ['苏冠', 'Scottish Championship'],
  ['瑞士超', 'Swiss Super League'], ['瑞典超', 'Swedish Allsvenskan'],
  ['挪超', 'Norwegian Eliteserien'], ['丹麦超', 'Danish Superliga'],
  ['丹麦甲', 'Danish 1st Division'], ['奥甲', 'Austrian Bundesliga'],
  ['土超', 'Turkish Super Lig'], ['土甲', 'Turkish 1. Lig'],
  ['俄超', 'Russian Premier League'], ['乌克超', 'Ukrainian Premier League'],
  ['波兰甲', 'Polish Ekstraklasa'], ['捷甲', 'Czech First League'],
  ['希腊超', 'Greek Super League'], ['塞尔超', 'Serbian SuperLiga'],
  ['克亚甲', 'Croatian First Football League'], ['罗甲', 'Romanian Liga I'],
  ['保甲', 'Bulgarian First League'], ['匈甲', 'Hungarian NB I'],
  ['立陶甲', 'Lithuanian A Lyga'], ['格鲁甲', 'Georgian Erovnuli Liga'],
  ['爱沙甲', 'Estonian Meistriliiga'], ['斯伐超', 'Slovak First League'],
  ['冰岛超', 'Icelandic Besta deild'], ['以超', 'Israeli Premier League'],
  ['沙特联', 'Saudi Pro League'], ['卡塔尔联', 'Qatar Stars League'],
  ['阿联酋超', 'UAE Pro League'], ['伊朗超', 'Iranian Persian Gulf Pro League'],
  ['澳超', 'Australian A-League'], ['印尼甲', 'Indonesia Liga 1'],
  ['泰超', 'Thai League 1'], ['泰甲', 'Thai League 2'],
  ['新加坡联', 'Singapore Premier League'], ['印度超', 'Indian Super League'],
  ['巴西甲', 'Brazil Serie A'], ['阿甲', 'Argentina Primera Division'],
  ['墨西超', 'Mexico Liga MX'], ['美乙', 'USL Championship'],
  ['中乙', 'China League Two'], ['中女超', "Chinese Women's Super League"],
  ['中U21', 'Chinese U21 League'], ['日职丙', 'Japanese J3 League'],
  ['韩K2联', 'Korean K League 2'], ['韩K3联', 'Korean K3 League'],
  // Confirmed Allsvenskan club names that previously showed placeholders.
  ['哥德堡盖斯', 'GAIS Gothenburg'], ['索尔纳', 'AIK Solna'],
  ['米亚尔比', 'Mjallby AIF'], ['卡尔马', 'Kalmar FF'],
  ['帕德博恩', 'SC Paderborn 07'], ['斯图加特', 'VfB Stuttgart'],
  ['柏林联合', '1. FC Union Berlin'], ['埃弗斯堡', 'SV 07 Elversberg'],
  ['奥格斯堡', 'FC Augsburg'], ['霍芬海姆', 'TSG Hoffenheim'],
  ['汉堡', 'Hamburger SV'], ['美因茨', 'Mainz 05'],
  ['勒沃库森', 'Bayer Leverkusen'], ['多特蒙德', 'Borussia Dortmund'],
  ['法兰克福', 'Eintracht Frankfurt'], ['门兴格拉德巴赫', 'Borussia Monchengladbach'],
  ['弗赖堡', 'SC Freiburg'], ['沃尔夫斯堡', 'VfL Wolfsburg'],
  ['云达不莱梅', 'Werder Bremen'], ['海登海姆', '1. FC Heidenheim'],
  ['圣保利', 'FC St. Pauli'], ['科隆', 'FC Cologne'],
  ['RB莱比锡', 'RB Leipzig'], ['莱比锡', 'RB Leipzig'],
  ['沙尔克04', 'Schalke 04'], ['汉诺威96', 'Hannover 96'],
  ['杜塞尔多夫', 'Fortuna Dusseldorf'], ['卡尔斯鲁厄', 'Karlsruher SC'],
  ['纽伦堡', '1. FC Nuremberg'], ['凯泽斯劳滕', '1. FC Kaiserslautern'],
  ['达姆施塔特', 'SV Darmstadt 98'], ['柏林赫塔', 'Hertha BSC'],
  ['巴列卡诺', 'Rayo Vallecano'], ['毕尔巴鄂竞技', 'Athletic Bilbao'],
  ['阿拉维斯', 'Deportivo Alaves'], ['里尔', 'Lille'],
  ['勒阿弗尔', 'Le Havre'], ['国际米兰', 'Inter Milan'], ['帕尔马', 'Parma'],
  ['塞维利亚', 'Sevilla'], ['皇家贝蒂斯', 'Real Betis'],
  ['皇家社会', 'Real Sociedad'], ['塞尔塔', 'Celta Vigo'],
  ['奥萨苏纳', 'Osasuna'], ['赫塔菲', 'Getafe'], ['赫罗纳', 'Girona'],
  ['西班牙人', 'Espanyol'], ['瓦伦西亚', 'Valencia'],
  ['马洛卡', 'Mallorca'], ['莱万特', 'Levante'], ['埃尔切', 'Elche'],
  ['尤文图斯', 'Juventus'], ['AC米兰', 'AC Milan'], ['那不勒斯', 'Napoli'],
  ['罗马', 'AS Roma'], ['拉齐奥', 'Lazio'], ['亚特兰大', 'Atalanta'],
  ['佛罗伦萨', 'Fiorentina'], ['博洛尼亚', 'Bologna'], ['都灵', 'Torino'],
  ['热那亚', 'Genoa'], ['乌迪内斯', 'Udinese'], ['萨索洛', 'Sassuolo'],
  ['莱切', 'Lecce'], ['科莫', 'Como'], ['维罗纳', 'Hellas Verona'],
  ['马赛', 'Marseille'], ['里昂', 'Lyon'], ['摩纳哥', 'Monaco'],
  ['尼斯', 'Nice'], ['雷恩', 'Rennes'], ['斯特拉斯堡', 'Strasbourg'],
  ['南特', 'Nantes'], ['朗斯', 'Lens'], ['布雷斯特', 'Brest'],
  ['图卢兹', 'Toulouse'], ['梅斯', 'Metz'], ['洛里昂', 'Lorient'],
  ['埃弗顿', 'Everton'], ['西汉姆联', 'West Ham United'],
  ['纽卡斯尔联', 'Newcastle United'], ['水晶宫', 'Crystal Palace'],
  ['狼队', 'Wolverhampton Wanderers'], ['南安普顿', 'Southampton'],
  ['莱斯特城', 'Leicester City'], ['伯恩利', 'Burnley'],
  ['谢菲尔德联', 'Sheffield United'], ['考文垂', 'Coventry City'],
  ['西布罗姆维奇', 'West Bromwich Albion'], ['伯明翰', 'Birmingham City'],
  ['诺维奇', 'Norwich City'], ['斯旺西', 'Swansea City'],
  ['查尔顿', 'Charlton Athletic'], ['布里斯托城', 'Bristol City'],
  ['牛津联队', 'Oxford United'], ['普利茅斯', 'Plymouth Argyle'],
  ['诺茨郡', 'Notts County'], ['AFC温布尔登', 'AFC Wimbledon'],
  ['阿贾克斯', 'Ajax'], ['埃因霍温', 'PSV Eindhoven'],
  ['费耶诺德', 'Feyenoord'], ['特温特', 'FC Twente'],
  ['本菲卡', 'Benfica'], ['波尔图', 'FC Porto'], ['葡萄牙体育', 'Sporting CP'],
  ['加拉塔萨雷', 'Galatasaray'], ['费内巴切', 'Fenerbahce'],
  ['贝西克塔斯', 'Besiktas'], ['凯尔特人', 'Celtic'], ['格拉斯哥流浪者', 'Rangers'],
  ['欧国联', 'UEFA Nations League'], ['中北美国联', 'CONCACAF Nations League'],
  ['女欧U19', "UEFA Women's U19"], ['女欧U17', "UEFA Women's U17"],
  ['日皇杯', "Emperor's Cup"], ['美职业', 'MLS'],
  ['非洲杯', 'Africa Cup of Nations'], ['英足总杯', 'FA Cup'],
  ['英锦赛', 'EFL Trophy'], ['巴西乙', 'Brazil Serie B'], ['智利杯', 'Chile Cup'],
  ['英超', 'English Premier League'], ['英冠', 'Championship'],
  ['德甲', 'Bundesliga'], ['德乙', '2. Bundesliga'],
  ['西甲', 'Spanish La Liga'], ['意甲', 'Italian Serie A'], ['法甲', 'French Ligue 1'],
  ['中超', 'Chinese Super League'], ['中甲', 'China League One'],
  ['日职联', 'Japanese J1 League'], ['日职乙', 'Japanese J2 League'],
  ['韩K联', 'Korean K League 1'], ['国际友谊', 'International Friendly'],
  ['阿森纳', 'Arsenal'], ['切尔西', 'Chelsea'], ['伯恩茅斯', 'Bournemouth'],
  ['热刺', 'Tottenham Hotspur'], ['托特纳姆热刺', 'Tottenham Hotspur'],
  ['曼彻斯特联', 'Manchester United'], ['曼联', 'Manchester United'],
  ['曼彻斯特城', 'Manchester City'], ['曼城', 'Manchester City'],
  ['利物浦', 'Liverpool'], ['富勒姆', 'Fulham'], ['利兹联', 'Leeds United'],
  ['伊普斯维奇', 'Ipswich Town'], ['桑德兰', 'Sunderland'],
  ['阿斯顿维拉', 'Aston Villa'], ['布伦特福德', 'Brentford'],
  ['诺丁汉森林', 'Nottingham Forest'], ['布莱顿', 'Brighton & Hove Albion'],
  ['皇家马德里', 'Real Madrid'], ['马德里竞技', 'Atletico Madrid'],
  ['巴塞罗那', 'Barcelona'], ['比利亚雷亚尔', 'Villarreal'],
  ['拜仁慕尼黑', 'Bayern Munich'], ['巴黎圣日耳曼', 'Paris Saint-Germain'],
  ['北爱尔兰', 'Northern Ireland'], ['格鲁吉亚', 'Georgia'],
  ['意大利', 'Italy'], ['土耳其', 'Turkey'], ['法国', 'France'],
  ['罗马尼亚', 'Romania'], ['瑞典', 'Sweden'], ['乌克兰', 'Ukraine'],
  ['匈牙利', 'Hungary'], ['黑山', 'Montenegro'], ['亚美尼亚', 'Armenia'],
  ['德国', 'Germany'], ['西班牙', 'Spain'], ['葡萄牙', 'Portugal'],
  ['荷兰', 'Netherlands'], ['克罗地亚', 'Croatia'], ['波兰', 'Poland'],
  ['丹麦', 'Denmark'], ['挪威', 'Norway'], ['芬兰', 'Finland'],
  ['瑞士', 'Switzerland'], ['奥地利', 'Austria'], ['希腊', 'Greece'],
  ['捷克', 'Czechia'], ['塞尔维亚', 'Serbia'], ['苏格兰', 'Scotland'],
  ['爱尔兰', 'Ireland'], ['中国台北', 'Chinese Taipei'],
  ['北马其顿', 'North Macedonia'], ['斯洛文尼亚', 'Slovenia'],
  ['卢森堡', 'Luxembourg'], ['保加利亚', 'Bulgaria'], ['摩尔多瓦', 'Moldova'],
  ['斯洛伐克', 'Slovakia'], ['爱沙尼亚', 'Estonia'], ['冰岛', 'Iceland'],
  ['白俄罗斯', 'Belarus'], ['白Russia', 'Belarus'], ['阿尔巴尼亚', 'Albania'],
  ['圣马力诺', 'San Marino'], ['安哥拉', 'Angola'], ['马拉维', 'Malawi'],
  ['圣文森特和格林纳丁斯', 'Saint Vincent and the Grenadines'],
  ['荷属圣马丁岛', 'Sint Maarten'], ['安提瓜和巴布达', 'Antigua and Barbuda'],
  ['阿鲁巴', 'Aruba'], ['阿根廷', 'Argentina'], ['贝宁', 'Benin'],
  ['哥伦比亚', 'Colombia'], ['秘鲁', 'Peru'], ['美国', 'USA'],
  ['加拿大', 'Canada'], ['法属圭亚那', 'French Guiana'], ['伯利兹', 'Belize'],
  ['墨西哥', 'Mexico'], ['智利', 'Chile'], ['印度', 'India'], ['中国', 'China'],
  ['波黑', 'Bosnia and Herzegovina'], ['乌兹别克斯坦', 'Uzbekistan'],
  ['乌兹别克', 'Uzbekistan'], ['菲律宾', 'Philippines'],
  ['哈萨克斯坦', 'Kazakhstan'], ['俄罗斯', 'Russia'], ['英格兰', 'England'],
  ['比利时', 'Belgium'], ['柬埔寨', 'Cambodia'], ['马来西亚', 'Malaysia'],
  ['印度尼西亚', 'Indonesia'], ['新西兰', 'New Zealand'], ['澳大利亚', 'Australia'],
  ['韩国', 'South Korea'], ['朝鲜', 'North Korea'], ['越南杯', 'Vietnam Cup'],
  ['越南', 'Vietnam'], ['泰国', 'Thailand'], ['日本', 'Japan'],
  ['缅甸', 'Myanmar'], ['老挝', 'Laos'], ['新加坡', 'Singapore'],
  ['伊朗', 'Iran'], ['伊拉克', 'Iraq'], ['沙特', 'Saudi Arabia'],
  // YYZB catalogue labels (2026-12-22): curated exact names only.
  ["以杯", "Israel State Cup"],
  ["伊朗甲", "Iran Azadegan League"],
  ["南非超", "South African Premiership"],
  ["印尼超", "Indonesia Super League"],
  ["土杯", "Turkish Cup"],
  ["埃及超", "Egyptian Premier League"],
  ["墨西女超", "Mexico Liga MX Femenil"],
  ["孟加拉联", "Bangladesh Premier League"],
  ["巴林超", "Bahrain Premier League"],
  ["巴林甲", "Bahrain Division 1"],
  ["希腊杯", "Greek Cup"],
  ["意超杯", "Supercoppa Italiana"],
  ["摩洛超", "Moroccan Botola Pro"],
  ["沙地甲", "Saudi First Division League"],
  ["牙买超", "Jamaica Premier League"],
  ["约超联", "Jordan Pro League"],
  ["葡U23", "Portugal U23 League"],
  ["越南联", "Vietnam V.League 1"],
  ["阿塞甲", "Azerbaijan First Division"],
  ["阿曼联", "Oman Professional League"],
  ["阿联酋甲", "UAE First Division League"],
  ["马来超", "Malaysia Super League"],
  ["高级银牌赛", "Hong Kong Senior Shield"],
  ["黄安嘉莱", "Hoang Anh Gia Lai"],
  ["河静红林", "Hong Linh Ha Tinh"],
  ["克尔曼", "Mes Kerman"],
  ["帕尔斯布什尔", "Pars Jonoubi Jam Bushehr"],
  ["宁平FC", "Ninh Binh FC"],
  ["越电信", "The Cong Viettel"],
  ["河内公安", "Hanoi Police"],
  ["北宁交通", "Bac Ninh"],
  ["塞柏", "Saipa"],
  ["沙赫尔巴巴克", "Mes Shahr-e Babak"],
  ["胡齐斯坦独立", "Esteghlal Khuzestan"],
  ["阿拉克铝业", "Aluminium Arak"],
  ["大不里士拖拉机", "Tractor"],
  ["佐伯阿汉", "Zob Ahan"],
  ["霍拉马巴德", "Kheybar Khorramabad"],
  ["法加尔瑟帕斯", "Fajr Sepasi"],
  ["佩坎", "Paykan"],
  ["塞帕汉", "Sepahan"],
  ["纳萨及玛赞达兰", "Nassaji Mazandaran"],
  ["波斯波利斯", "Persepolis"],
  ["查多马卢阿尔达坎", "Chadormalu Ardakan"],
  ["胡齐斯坦钢铁", "Foolad Khuzestan"],
  ["高尔高赫", "Gol Gohar"],
  ["德瓦FC", "Dewa United"],
  ["巴厘联", "Bali United"],
  ["马鲁特联", "Malut United"],
  ["斯乐门", "PSS Sleman"],
  ["加鲁达亚克萨", "Garudayaksa"],
  ["帕尔斯巴亚", "Persebaya Surabaya"],
  ["佩斯克", "Persik Kediri"],
  ["杰帕拉", "Persijap Jepara"],
  ["佩西加雅加达", "Persija Jakarta"],
  ["马都拉联", "Madura United"],
  ["培斯塔坦格朗", "Persita Tangerang"],
  ["万隆", "Persib Bandung"],
  ["婆罗洲FC", "Borneo FC"],
  ["马兰", "Arema Malang"],
  ["罗勇", "Rayong FC"],
  ["斯沙克特联", "Sisaket United"],
  ["曼谷联合队", "Bangkok United"],
  ["清莱联", "Chiangrai United"],
  ["阿尤塔亚联", "Ayutthaya United"],
  ["狮子港", "Port FC"],
  ["巴蜀府", "PT Prachuap"],
  ["素可泰", "Sukhothai FC"],
  ["巴吞联", "BG Pathum United"],
  ["乌泰他尼", "Uthai Thani"],
  ["武里南联", "Buriram United"],
  ["帕塔尼", "Pattani FC"],
  ["春武里", "Chonburi FC"],
  ["南奔战士", "Lamphun Warriors"],
  ["拉查布里府", "Ratchaburi FC"],
  ["查英特", "Chainat Hornbill"],
  ["柔佛", "Johor Darul Ta'zim"],
  ["雪州", "Selangor"],
  ["丁加奴", "Terengganu"],
  ["古晋足协", "Kuching City"],
  ["邦加罗尔", "Bengaluru FC"],
  ["果阿", "FC Goa"],
  ["ATK莫亨巴根", "ATK Mohun Bagan"],
  ["科尼亚体育", "Konyaspor"],
  ["尤姆尼耶士邦", "Umraniyespor"],
  ["卡斯帕萨", "Kasimpasa"],
  ["阿美德", "Amedspor"],
  ["伊斯坦布尔巴萨克塞尔", "Istanbul Basaksehir"],
  ["布尔萨体育", "Bursaspor"],
  ["锡瓦斯体育", "Sivasspor"],
  ["萨姆松体育", "Samsunspor"],
  ["埃尔祖鲁姆体育", "Erzurumspor FK"],
  ["安塔利亚体育", "Antalyaspor"],
  ["里泽体育", "Rizespor"],
  ["阿拉尼亚体育", "Alanyaspor"],
  ["科贾埃利体育", "Kocaelispor"],
  ["哥兹塔比", "Goztepe"],
  ["科鲁姆", "Corum FK"],
  ["特拉布宗体育", "Trabzonspor"],
  ["埃斯基谢希尔体育", "Eskisehirspor"],
  ["巴里科斯士邦", "Balikesirspor"],
  ["摩丝体育", "Musspor"],
  ["瓦迪格拉", "Wadi Degla"],
  ["恩比", "ENPPI"],
  ["马哈拉", "Ghazl El Mahalla"],
  ["阿拉伯建筑", "Arab Contractors"],
  ["国家银行俱乐部", "National Bank of Egypt"],
  ["奥林比亚艾卡纳", "Olympic El Qanah"],
  ["马斯里", "Al Masry"],
  ["艾尔格纳", "El Gouna"],
  ["史莫哈", "Smouha"],
  ["金字塔", "Pyramids FC"],
  ["扎马雷克", "Zamalek"],
  ["塔拉贾伊什", "Tala'ea El Gaish"],
  ["切拉米卡克里奥帕特拉", "Ceramica Cleopatra"],
  ["开罗国民", "Al Ahly"],
  ["佩特捷德", "Petrojet"],
  ["富图雷", "Future FC"],
  ["泽德FC", "ZED FC"],
  ["马格里布菲斯", "Maghreb Fes"],
  ["拉巴特皇家武装", "FAR Rabat"],
  ["阿迈勒提兹尼特", "Amal Tiznit"],
  ["拉加竞技", "Raja Casablanca"],
  ["卡萨布兰卡维达德", "Wydad Casablanca"],
  ["奥兰多海盗", "Orlando Pirates"],
  ["德班城", "Durban City"],
  ["敦伯霍登", "Dunbeholden"],
  ["阿内特加登斯", "Arnett Gardens"],
  ["竞技联队", "Racing United"],
  ["普莱森特法山", "Mount Pleasant"],
  ["蒙特歌湾联", "Montego Bay United"],
  ["磨力尼斯联", "Molynes United"],
  ["查珀尔顿", "Chapelton Maroons"],
  ["侯塞因", "Al-Hussein"],
  ["连姆沙", "Al-Ramtha"],
  ["安曼团结", "Amman United"],
  ["伊迪法克", "Al-Ettifaq"],
  ["艾阿利", "Al-Ahli"],
  ["麦纳麦", "Manama Club"],
  ["拿杰玛", "Al-Najma"],
  ["阿伊迪哈德", "Al-Ittihad"],
  ["阿曼FC", "Oman Club"],
  ["迪赫弗", "Dhofar"],
  ["巴赫拉", "Bahla"],
  ["酋长", "Emirates Club"],
  ["迪巴", "Dibba"],
  ["阿拉比欧姆古温", "Al Arabi Umm Al Quwain"],
  ["哈塔", "Hatta"],
  ["迪拜联合", "Dubai United"],
  ["伊蒂哈德卡尔巴", "Ittihad Kalba"],
  ["般尼亚斯", "Baniyas"],
  ["阿治曼", "Ajman"],
  ["迪拜胜利", "Al Nasr Dubai"],
  ["豪尔费坎", "Khor Fakkan"],
  ["沙迦", "Sharjah"],
  ["艾因", "Al Ain"],
  ["阿布扎比半岛", "Al Jazira"],
  ["迪哈夫拉", "Al Dhafra"],
  ["迪拜青年国民", "Shabab Al Ahli Dubai"],
  ["阿布扎比统一", "Al Wahda Abu Dhabi"],
  ["巴库体育FK", "Baku Sporting FK"],
  ["卡云艾夫拉克", "Karvan Yevlakh"],
  ["萨巴伊", "Sebail FK"],
  ["扎塔拉", "Zagatala"],
  ["古萨尔", "Qusar"],
  ["达马克", "Damac"],
  ["安瓦尔SA", "Al-Anwar"],
  ["阿卡夏普尔", "Hapoel Acre"],
  ["哈浦尔耶路撒冷", "Hapoel Jerusalem"],
  ["里雄莱锡安夏普尔", "Hapoel Rishon LeZion"],
  ["迪克瓦夏普尔", "Hapoel Petah Tikva"],
  ["夏普尔", "Hapoel"],
  ["基菲萨", "Kifisia"],
  ["卡拉玛达", "Kalamata"],
  ["特里波利斯", "Asteras Tripolis"],
  ["拉里萨", "AEL Larissa"],
  ["町田泽维亚", "Machida Zelvia"],
  ["柏太阳神", "Kashiwa Reysol"],
  ["广岛三箭", "Sanfrecce Hiroshima"],
  ["大阪钢巴", "Gamba Osaka"],
  ["横滨FC", "Yokohama FC"],
  ["横滨水手", "Yokohama F. Marinos"],
  ["清水鼓动", "Shimizu S-Pulse"],
  ["鹿岛鹿角", "Kashima Antlers"],
  ["辛达卡拉U23", "Santa Clara U23"],
  ["里奥阿维U23", "Rio Ave U23"],
  ["波尔图B队", "FC Porto B"],
  ["葡萄牙体育B队", "Sporting CP B"],
  ["莱里亚", "Uniao Leiria"],
  ["费尔格拉斯", "Felgueiras"],
  ["通德拉", "Tondela"],
  ["本菲卡B队", "Benfica B"],
  ["布拉加", "SC Braga"],
  ["维塞乌", "Academico Viseu"],
  ["埃斯托里尔", "Estoril"],
  ["曼斯菲尔德", "Mansfield Town"],
  ["莱顿东方", "Leyton Orient"],
  ["巴尼特", "Barnet"],
  ["卢顿", "Luton Town"],
  ["布莱克浦", "Blackpool"],
  ["韦康比流浪者", "Wycombe Wanderers"],
  ["阿布罗斯", "Arbroath"],
  ["因弗内斯", "Inverness Caledonian Thistle"],
  ["艾尔联", "Ayr United"],
  ["摩顿", "Greenock Morton"],
  ["墨西哥美洲队女足", "Club America Women"],
  ["蒙特瑞女足", "Monterrey Women"],
  ["PWD体育", "PWD Sports Club"],
  ["巴斯顺达拉国王", "Bashundhara Kings"],
  ["大埔", "Tai Po"],
  ["东方", "Eastern"],
  ["B队", " B"],
  ["永亚卡达", "PSIM Yogyakarta"],
  ["米勒瓦普甲比", "Punjab FC"],
  ["法尔德FC", "Fard Alborz"],
  ["阿达纳1954", "Adana 1954"],
  ["海法", "Haifa"],
  ["加兹温", "Qazvin"],
  ["纳夫特", "Naft"],
  ["塞萨洛尼基", "Thessaloniki"],
  ["巴杨卡拉泗水联", "Bhayangkara Surabaya United"],
  ["加济安泰普大都会", "Gaziantep Buyuksehir"],
  ["哈哲尔", "Al-Hajer"],
  ["阿基纳扎力", "Maccabi Ahi Nazareth"],
  ['卡塔尔', 'Qatar'], ['阿联酋', 'UAE'], ['中亚女', 'Central Asia Women '],
  ['女足', ' Women '], ['后备队', ' Reserves'], ['足球', 'Football'],
  ['赫克莫古特拉仲', 'Hekimoglu Trabzon'], ['艾沙镇', 'Isa Town'],
  ['茨普帕', 'Chippa United'],
];
const chineseMap = new Map(chineseAliases);
// Match longer labels first, in one pass: e.g. 中北美国联 must not first become
// 中北USA联, and 印度尼西亚 must not first become India尼西亚.
const chinesePattern = new RegExp(chineseAliases.map(([from]) => from)
  .sort((a, b) => b.length - a.length).join('|'), 'g');

export function providerEnglishName(value) {
  if (!value || typeof value !== 'object') return '';
  return firstFootballName(value.name_en, value.en_name, value.english_name,
    value.nameEn, value.englishName, value.en);
}

/** Prefer a nonempty provider English name; never let a blank field hide a fallback. */
export function firstFootballName(...values) {
  for (const value of values) {
    if (value && typeof value === 'object') {
      const name = firstFootballName(providerEnglishName(value), value.name);
      if (name) return name;
    } else if (typeof value === 'string' && value.trim()) {
      return value.trim();
    }
  }
  return '';
}

export function englishFootballName(value, kind = 'team') {
  const original = firstFootballName(value);
  if (!original) return '';
  let text = original.replace(chinesePattern, from => chineseMap.get(from));
  text = text.replace(/女(?=U\d|$)/g, ' Women ').replace(/\s+/g, ' ').trim();
  if (/^INTERF$/i.test(text)) return 'International Friendly';

  const latin = latinText(text);
  if (kind === 'league') return leagueAliases.get(key(latin)) ?? text;

  // Strip provider descriptors before resolving a country/club, including
  // already-transliterated names saved by earlier versions of the importer.
  const stripped = latin.replace(
    /^(?:(?:cau lac bo(?: bong da)?|clb|doi tuyen(?: quoc gia| qg)?|dtqg)\s+)+/i, '',
  ).replace(/\bNu\b/gi, 'Women').replace(/\s+/g, ' ').trim();
  if (!stripped) return text;
  const qualifiers = stripped.match(/\s+((?:(?:Women|U\d{1,2}|Reserves|II|B)\s*)+)$/i);
  const suffix = qualifiers?.[0] ?? '';
  const base = suffix ? stripped.slice(0, -suffix.length) : stripped;
  const alias = teamAliases.get(key(base));
  if (alias) return `${alias}${suffix}`.trim();

  // Keep ordinary Latin proper names (e.g. FC Köln) intact. Vietnamese proper
  // names without a known English alias use a readable Latin transliteration.
  const isVietnamese = /[ăâđêôơưĂÂĐÊÔƠƯ\u1ea0-\u1ef9]/u.test(text);
  const changedDescriptor = stripped !== latin;
  return (changedDescriptor || isVietnamese ? stripped : text)
    .replace(/([a-z0-9])(?=U\d{1,2}\b)/gi, '$1 ').trim();
}

// Display-only fallback for Chinese names with no curated alias (new YYZB
// clubs/leagues): generic football terms translate, remaining characters
// become joined pinyin so no Chinese stays on screen. Curated aliases above
// always win first; englishFootballName stays identity-safe and unchanged.
const genericChineseTerms = [
  ['足球俱乐部', ' Football Club '],
  ['足球會', ' Football Club '],
  ['俱乐部', ' Club '],
  ['俱樂部', ' Club '],
  ['超级联赛', ' Premier League '],
  ['超級聯賽', ' Premier League '],
  ['甲级联赛', ' Division 1 '],
  ['乙级联赛', ' Division 2 '],
  ['丙级联赛', ' Division 3 '],
  ['联赛', ' League '],
  ['聯賽', ' League '],
  ['锦标赛', ' Championship '],
  ['錦標賽', ' Championship '],
  ['资格赛', ' Qualifying '],
  ['資格賽', ' Qualifying '],
  ['友谊赛', ' Friendly '],
  ['友誼賽', ' Friendly '],
  ['邀请赛', ' Invitational '],
  ['公开赛', ' Open '],
  ['公開賽', ' Open '],
  ['杯赛', ' Cup '],
  ['盃賽', ' Cup '],
  ['女足', ' Women '],
  ['女子', ' Women '],
  ['男足', ' Men '],
  ['青年队', ' Youth '],
  ['青年隊', ' Youth '],
  ['青少年', ' Youth '],
  ['后备队', ' Reserves '],
  ['後備隊', ' Reserves '],
  ['预备队', ' Reserves '],
  ['預備隊', ' Reserves '],
  ['梯队', ' Academy '],
  ['大学', ' University '],
  ['大學', ' University '],
  ['学院', ' Academy '],
  ['學院', ' Academy '],
  ['体育', ' Sports '],
  ['體育', ' Sports '],
  ['竞技', ' Athletic '],
  ['競技', ' Athletic '],
  ['联合', ' United '],
  ['聯合', ' United '],
  ['流浪者', ' Wanderers '],
  ['皇家', ' Royal '],
  ['独立', ' Independent '],
  ['獨立', ' Independent '],
  ['国家队', ' National Team '],
  ['國家隊', ' National Team '],
  ['城市', ' City '],
  ['球队', ' Team '],
  ['球隊', ' Team '],
  ['青年', ' Youth '],
  ['少年', ' Junior '],
  ['超级', ' Super '],
  ['超級', ' Super '],
  ['甲级', ' Division 1 '],
  ['乙级', ' Division 2 '],
  ['丙级', ' Division 3 '],
  ['足球', ' Football '],
  ['冠军', ' Champions '],
  ['冠軍', ' Champions '],
  ['迪拜', ' Dubai '],
  ['吉达', ' Jeddah '],
  ['曼谷', ' Bangkok '],
  ['雅加达', ' Jakarta '],
  ['吉隆坡', ' Kuala Lumpur '],
  ['河内', ' Hanoi '],
  ['胡志明', ' Ho Chi Minh '],
  ['万象', ' Vientiane '],
  ['金边', ' Phnom Penh '],
  ['仰光', ' Yangon '],
  ['达卡', ' Dhaka '],
  ['加德满都', ' Kathmandu '],
  ['科伦坡', ' Colombo '],
  ['德黑兰', ' Tehran '],
  ['巴格达', ' Baghdad '],
  ['利雅得', ' Riyadh '],
  ['多哈', ' Doha '],
  ['阿布扎比', ' Abu Dhabi '],
  ['科威特', ' Kuwait '],
  ['马斯喀特', ' Muscat '],
  ['安曼', ' Amman '],
  ['贝鲁特', ' Beirut '],
  ['大马士革', ' Damascus '],
  ['耶路撒冷', ' Jerusalem '],
  ['开罗', ' Cairo '],
  ['拉巴特', ' Rabat '],
  ['突尼斯', ' Tunis '],
  ['阿尔及尔', ' Algiers '],
  ['的黎波里', ' Tripoli '],
  ['约翰内斯堡', ' Johannesburg '],
  ['开普敦', ' Cape Town '],
  ['拉各斯', ' Lagos '],
  ['阿克拉', ' Accra '],
  ['内罗毕', ' Nairobi '],
  ['罗安达', ' Luanda '],
  ['卢萨卡', ' Lusaka '],
  ['哈拉雷', ' Harare '],
  ['马普托', ' Maputo '],
  ['坎帕拉', ' Kampala '],
  ['亚的斯亚贝巴', ' Addis Ababa '],
];
const genericChinesePattern = new RegExp(genericChineseTerms.map(([from]) => from)
  .sort((a, b) => b.length - a.length).join('|'), 'g');
const genericChineseMap = new Map(genericChineseTerms);
// GB2312 character -> toneless pinyin (Unihan kMandarin), packed as parallel
// strings; parsed once on first use, no network/cache/KV cost.
const pinyinChars =
  "啊阿埃挨哎唉哀皑癌蔼矮艾碍爱隘鞍氨安俺按暗岸胺案肮昂盎凹敖熬翱袄傲奥懊澳芭捌扒叭吧笆八疤巴拔跋靶把耙坝霸罢爸白柏百摆佰败拜稗斑班搬扳般颁板版扮拌伴瓣半办绊邦帮梆榜膀绑棒磅蚌镑傍谤苞" +
  "胞包褒剥薄雹保堡饱宝抱报暴豹鲍爆杯碑悲卑北辈背贝钡倍狈备惫焙被奔苯本笨崩绷甭泵蹦迸逼鼻比鄙笔彼碧蓖蔽毕毙毖币庇痹闭敝弊必辟壁臂避陛鞭边编贬扁便变卞辨辩辫遍标彪膘表鳖憋别瘪彬斌濒滨宾" +
  "摈兵冰柄丙秉饼炳病并玻菠播拨钵波博勃搏铂箔伯帛舶脖膊渤泊驳捕卜哺补埠不布步簿部怖擦猜裁材才财睬踩采彩菜蔡餐参蚕残惭惨灿苍舱仓沧藏操糙槽曹草厕策侧册测层蹭插叉茬茶查碴搽察岔差诧拆柴豺" +
  "搀掺蝉馋谗缠铲产阐颤昌猖场尝常长偿肠厂敞畅唱倡超抄钞朝嘲潮巢吵炒车扯撤掣彻澈郴臣辰尘晨忱沉陈趁衬撑称城橙成呈乘程惩澄诚承逞骋秤吃痴持匙池迟弛驰耻齿侈尺赤翅斥炽充冲虫崇宠抽酬畴踌稠愁" +
  "筹仇绸瞅丑臭初出橱厨躇锄雏滁除楚础储矗搐触处揣川穿椽传船喘串疮窗幢床闯创吹炊捶锤垂春椿醇唇淳纯蠢戳绰疵茨磁雌辞慈瓷词此刺赐次聪葱囱匆从丛凑粗醋簇促蹿篡窜摧崔催脆瘁粹淬翠村存寸磋撮搓" +
  "措挫错搭达答瘩打大呆歹傣戴带殆代贷袋待逮怠耽担丹单郸掸胆旦氮但惮淡诞弹蛋当挡党荡档刀捣蹈倒岛祷导到稻悼道盗德得的蹬灯登等瞪凳邓堤低滴迪敌笛狄涤翟嫡抵底地蒂第帝弟递缔颠掂滇碘点典靛垫" +
  "电佃甸店惦奠淀殿碉叼雕凋刁掉吊钓调跌爹碟蝶迭谍叠丁盯叮钉顶鼎锭定订丢东冬董懂动栋侗恫冻洞兜抖斗陡豆逗痘都督毒犊独读堵睹赌杜镀肚度渡妒端短锻段断缎堆兑队对墩吨蹲敦顿囤钝盾遁掇哆多夺垛" +
  "躲朵跺舵剁惰堕蛾峨鹅俄额讹娥恶厄扼遏鄂饿恩而儿耳尔饵洱二贰发罚筏伐乏阀法珐藩帆番翻樊矾钒繁凡烦反返范贩犯饭泛坊芳方肪房防妨仿访纺放菲非啡飞肥匪诽吠肺废沸费芬酚吩氛分纷坟焚汾粉奋份忿" +
  "愤粪丰封枫蜂峰锋风疯烽逢冯缝讽奉凤佛否夫敷肤孵扶拂辐幅氟符伏俘服浮涪福袱弗甫抚辅俯釜斧脯腑府腐赴副覆赋复傅付阜父腹负富讣附妇缚咐噶嘎该改概钙盖溉干甘杆柑竿肝赶感秆敢赣冈刚钢缸肛纲岗" +
  "港杠篙皋高膏羔糕搞镐稿告哥歌搁戈鸽胳疙割革葛格蛤阁隔铬个各给根跟耕更庚羹埂耿梗工攻功恭龚供躬公宫弓巩汞拱贡共钩勾沟苟狗垢构购够辜菇咕箍估沽孤姑鼓古蛊骨谷股故顾固雇刮瓜剐寡挂褂乖拐怪" +
  "棺关官冠观管馆罐惯灌贯光广逛瑰规圭硅归龟闺轨鬼诡癸桂柜跪贵刽辊滚棍锅郭国果裹过哈骸孩海氦亥害骇酣憨邯韩含涵寒函喊罕翰撼捍旱憾悍焊汗汉夯杭航壕嚎豪毫郝好耗号浩呵喝荷菏核禾和何合盒貉阂" +
  "河涸赫褐鹤贺嘿黑痕很狠恨哼亨横衡恒轰哄烘虹鸿洪宏弘红喉侯猴吼厚候后呼乎忽瑚壶葫胡蝴狐糊湖弧虎唬护互沪户花哗华猾滑画划化话槐徊怀淮坏欢环桓还缓换患唤痪豢焕涣宦幻荒慌黄磺蝗簧皇凰惶煌晃" +
  "幌恍谎灰挥辉徽恢蛔回毁悔慧卉惠晦贿秽会烩汇讳诲绘荤昏婚魂浑混豁活伙火获或惑霍货祸击圾基机畸稽积箕肌饥迹激讥鸡姬绩缉吉极棘辑籍集及急疾汲即嫉级挤几脊己蓟技冀季伎祭剂悸济寄寂计记既忌际" +
  "妓继纪嘉枷夹佳家加荚颊贾甲钾假稼价架驾嫁歼监坚尖笺间煎兼肩艰奸缄茧检柬碱硷拣捡简俭剪减荐槛鉴践贱见键箭件健舰剑饯渐溅涧建僵姜将浆江疆蒋桨奖讲匠酱降蕉椒礁焦胶交郊浇骄娇嚼搅铰矫侥脚狡" +
  "角饺缴绞剿教酵轿较叫窖揭接皆秸街阶截劫节桔杰捷睫竭洁结解姐戒藉芥界借介疥诫届巾筋斤金今津襟紧锦仅谨进靳晋禁近烬浸尽劲荆兢茎睛晶鲸京惊精粳经井警景颈静境敬镜径痉靖竟竞净炯窘揪究纠玖韭" +
  "久灸九酒厩救旧臼舅咎就疚鞠拘狙疽居驹菊局咀矩举沮聚拒据巨具距踞锯俱句惧炬剧捐鹃娟倦眷卷绢撅攫抉掘倔爵觉决诀绝均菌钧军君峻俊竣浚郡骏喀咖卡咯开揩楷凯慨刊堪勘坎砍看康慷糠扛抗亢炕考拷烤" +
  "靠坷苛柯棵磕颗科壳咳可渴克刻客课肯啃垦恳坑吭空恐孔控抠口扣寇枯哭窟苦酷库裤夸垮挎跨胯块筷侩快宽款匡筐狂框矿眶旷况亏盔岿窥葵奎魁傀馈愧溃坤昆捆困括扩廓阔垃拉喇蜡腊辣啦莱来赖蓝婪栏拦篮" +
  "阑兰澜谰揽览懒缆烂滥琅榔狼廊郎朗浪捞劳牢老佬姥酪烙涝勒乐雷镭蕾磊累儡垒擂肋类泪棱楞冷厘梨犁黎篱狸离漓理李里鲤礼莉荔吏栗丽厉励砾历利傈例俐痢立粒沥隶力璃哩俩联莲连镰廉怜涟帘敛脸链恋炼" +
  "练粮凉梁粱良两辆量晾亮谅撩聊僚疗燎寥辽潦了撂镣廖料列裂烈劣猎琳林磷霖临邻鳞淋凛赁吝拎玲菱零龄铃伶羚凌灵陵岭领另令溜琉榴硫馏留刘瘤流柳六龙聋咙笼窿隆垄拢陇楼娄搂篓漏陋芦卢颅庐炉掳卤虏" +
  "鲁麓碌露路赂鹿潞禄录陆戮驴吕铝侣旅履屡缕虑氯律率滤绿峦挛孪滦卵乱掠略抡轮伦仑沦纶论萝螺罗逻锣箩骡裸落洛骆络妈麻玛码蚂马骂嘛吗埋买麦卖迈脉瞒馒蛮满蔓曼慢漫谩芒茫盲氓忙莽猫茅锚毛矛铆卯" +
  "茂冒帽貌贸么玫枚梅酶霉煤没眉媒镁每美昧寐妹媚门闷们萌蒙檬盟锰猛梦孟眯醚靡糜迷谜弥米秘觅泌蜜密幂棉眠绵冕免勉娩缅面苗描瞄藐秒渺庙妙蔑灭民抿皿敏悯闽明螟鸣铭名命谬摸摹蘑模膜磨摩魔抹末莫" +
  "墨默沫漠寞陌谋牟某拇牡亩姆母墓暮幕募慕木目睦牧穆拿哪呐钠那娜纳氖乃奶耐奈南男难囊挠脑恼闹淖呢馁内嫩能妮霓倪泥尼拟你匿腻逆溺蔫拈年碾撵捻念娘酿鸟尿捏聂孽啮镊镍涅您柠狞凝宁拧泞牛扭钮纽" +
  "脓浓农弄奴努怒女暖虐疟挪懦糯诺哦欧鸥殴藕呕偶沤啪趴爬帕怕琶拍排牌徘湃派攀潘盘磐盼畔判叛乓庞旁耪胖抛咆刨炮袍跑泡呸胚培裴赔陪配佩沛喷盆砰抨烹澎彭蓬棚硼篷膨朋鹏捧碰坯砒霹批披劈琵毗啤脾" +
  "疲皮匹痞僻屁譬篇偏片骗飘漂瓢票撇瞥拼频贫品聘乒坪苹萍平凭瓶评屏坡泼颇婆破魄迫粕剖扑铺仆莆葡菩蒲埔朴圃普浦谱曝瀑期欺栖戚妻七凄漆柒沏其棋奇歧畦崎脐齐旗祈祁骑起岂乞企启契砌器气迄弃汽泣" +
  "讫掐恰洽牵扦钎铅千迁签仟谦乾黔钱钳前潜遣浅谴堑嵌欠歉枪呛腔羌墙蔷强抢橇锹敲悄桥瞧乔侨巧鞘撬翘峭俏窍切茄且怯窃钦侵亲秦琴勤芹擒禽寝沁青轻氢倾卿清擎晴氰情顷请庆琼穷秋丘邱球求囚酋泅趋区" +
  "蛆曲躯屈驱渠取娶龋趣去圈颧权醛泉全痊拳犬券劝缺炔瘸却鹊榷确雀裙群然燃冉染瓤壤攘嚷让饶扰绕惹热壬仁人忍韧任认刃妊纫扔仍日戎茸蓉荣融熔溶容绒冗揉柔肉茹蠕儒孺如辱乳汝入褥软阮蕊瑞锐闰润若" +
  "弱撒洒萨腮鳃塞赛三叁伞散桑嗓丧搔骚扫嫂瑟色涩森僧莎砂杀刹沙纱傻啥煞筛晒珊苫杉山删煽衫闪陕擅赡膳善汕扇缮墒伤商赏晌上尚裳梢捎稍烧芍勺韶少哨邵绍奢赊蛇舌舍赦摄射慑涉社设砷申呻伸身深娠绅" +
  "神沈审婶甚肾慎渗声生甥牲升绳省盛剩胜圣师失狮施湿诗尸虱十石拾时什食蚀实识史矢使屎驶始式示士世柿事拭誓逝势是嗜噬适仕侍释饰氏市恃室视试收手首守寿授售受瘦兽蔬枢梳殊抒输叔舒淑疏书赎孰熟" +
  "薯暑曙署蜀黍鼠属术述树束戍竖墅庶数漱恕刷耍摔衰甩帅栓拴霜双爽谁水睡税吮瞬顺舜说硕朔烁斯撕嘶思私司丝死肆寺嗣四伺似饲巳松耸怂颂送宋讼诵搜艘擞嗽苏酥俗素速粟僳塑溯宿诉肃酸蒜算虽隋随绥髓" +
  "碎岁穗遂隧祟孙损笋蓑梭唆缩琐索锁所塌他它她塔獭挞蹋踏胎苔抬台泰酞太态汰坍摊贪瘫滩坛檀痰潭谭谈坦毯袒碳探叹炭汤塘搪堂棠膛唐糖倘躺淌趟烫掏涛滔绦萄桃逃淘陶讨套特藤腾疼誊梯剔踢锑提题蹄啼" +
  "体替嚏惕涕剃屉天添填田甜恬舔腆挑条迢眺跳贴铁帖厅听烃汀廷停亭庭挺艇通桐酮瞳同铜彤童桶捅筒统痛偷投头透凸秃突图徒途涂屠土吐兔湍团推颓腿蜕褪退吞屯臀拖托脱鸵陀驮驼椭妥拓唾挖哇蛙洼娃瓦袜" +
  "歪外豌弯湾玩顽丸烷完碗挽晚皖惋宛婉万腕汪王亡枉网往旺望忘妄威巍微危韦违桅围唯惟为潍维苇萎委伟伪尾纬未蔚味畏胃喂魏位渭谓尉慰卫瘟温蚊文闻纹吻稳紊问嗡翁瓮挝蜗涡窝我斡卧握沃巫呜钨乌污诬" +
  "屋无芜梧吾吴毋武五捂午舞伍侮坞戊雾晤物勿务悟误昔熙析西硒矽晰嘻吸锡牺稀息希悉膝夕惜熄烯溪汐犀檄袭席习媳喜铣洗系隙戏细瞎虾匣霞辖暇峡侠狭下厦夏吓掀锨先仙鲜纤咸贤衔舷闲涎弦嫌显险现献县" +
  "腺馅羡宪陷限线相厢镶香箱襄湘乡翔祥详想响享项巷橡像向象萧硝霄削哮嚣销消宵淆晓小孝校肖啸笑效楔些歇蝎鞋协挟携邪斜胁谐写械卸蟹懈泄泻谢屑薪芯锌欣辛新忻心信衅星腥猩惺兴刑型形邢行醒幸杏性" +
  "姓兄凶胸匈汹雄熊休修羞朽嗅锈秀袖绣墟戌需虚嘘须徐许蓄酗叙旭序畜恤絮婿绪续轩喧宣悬旋玄选癣眩绚靴薛学穴雪血勋熏循旬询寻驯巡殉汛训讯逊迅压押鸦鸭呀丫芽牙蚜崖衙涯雅哑亚讶焉咽阉烟淹盐严研" +
  "蜒岩延言颜阎炎沿奄掩眼衍演艳堰燕厌砚雁唁彦焰宴谚验殃央鸯秧杨扬佯疡羊洋阳氧仰痒养样漾邀腰妖瑶摇尧遥窑谣姚咬舀药要耀椰噎耶爷野冶也页掖业叶曳腋夜液一壹医揖铱依伊衣颐夷遗移仪胰疑沂宜姨" +
  "彝椅蚁倚已乙矣以艺抑易邑屹亿役臆逸肄疫亦裔意毅忆义益溢诣议谊译异翼翌绎茵荫因殷音阴姻吟银淫寅饮尹引隐印英樱婴鹰应缨莹萤营荧蝇迎赢盈影颖硬映哟拥佣臃痈庸雍踊蛹咏泳涌永恿勇用幽优悠忧尤" +
  "由邮铀犹油游酉有友右佑釉诱又幼迂淤于盂榆虞愚舆余俞逾鱼愉渝渔隅予娱雨与屿禹宇语羽玉域芋郁吁遇喻峪御愈欲狱育誉浴寓裕预豫驭鸳渊冤元垣袁原援辕园员圆猿源缘远苑愿怨院曰约越跃钥岳粤月悦阅" +
  "耘云郧匀陨允运蕴酝晕韵孕匝砸杂栽哉灾宰载再在咱攒暂赞赃脏葬遭糟凿藻枣早澡蚤躁噪造皂灶燥责择则泽贼怎增憎曾赠扎喳渣札轧铡闸眨栅榨咋乍炸诈摘斋宅窄债寨瞻毡詹粘沾盏斩辗崭展蘸栈占战站湛绽" +
  "樟章彰漳张掌涨杖丈帐账仗胀瘴障招昭找沼赵照罩兆肇召遮折哲蛰辙者锗蔗这浙珍斟真甄砧臻贞针侦枕疹诊震振镇阵蒸挣睁征狰争怔整拯正政帧症郑证芝枝支吱蜘知肢脂汁之织职直植殖执值侄址指止趾只旨" +
  "纸志挚掷至致置帜峙制智秩稚质炙痔滞治窒中盅忠钟衷终种肿重仲众舟周州洲诌粥轴肘帚咒皱宙昼骤珠株蛛朱猪诸诛逐竹烛煮拄瞩嘱主著柱助蛀贮铸筑住注祝驻抓爪拽专砖转撰赚篆桩庄装妆撞壮状椎锥追赘" +
  "坠缀谆准捉拙卓桌琢茁酌啄着灼浊兹咨资姿滋淄孜紫仔籽滓子自渍字鬃棕踪宗综总纵邹走奏揍租足卒族祖诅阻组钻纂嘴醉最罪尊遵昨左佐柞做作坐座亍丌兀丐廿卅丕亘丞鬲孬噩丨禺丿匕乇夭爻卮氐囟胤馗毓" +
  "睾鼗丶亟鼐乜乩亓芈孛啬嘏仄厍厝厣厥厮靥赝匚叵匦匮匾赜卦卣刂刈刎刭刳刿剀剌剞剡剜蒯剽劂劁劐劓冂罔亻仃仉仂仨仡仫仞伛仳伢佤仵伥伧伉伫佞佧攸佚佝佟佗伲伽佶佴侑侉侃侏佾佻侪佼侬侔俦俨俪俅俚" +
  "俣俜俑俟俸倩偌俳倬倏倮倭俾倜倌倥倨偾偃偕偈偎偬偻傥傧傩傺僖儆僭僬僦僮儇儋仝氽佘佥俎龠汆籴兮巽黉馘冁夔勹匍訇匐凫夙兕亠兖亳衮袤亵脔裒禀嬴蠃羸冫冱冽冼凇冖冢冥讠讦讧讪讴讵讷诂诃诋诏诎诒" +
  "诓诔诖诘诙诜诟诠诤诨诩诮诰诳诶诹诼诿谀谂谄谇谌谏谑谒谔谕谖谙谛谘谝谟谠谡谥谧谪谫谮谯谲谳谵谶卩卺阝阢阡阱阪阽阼陂陉陔陟陧陬陲陴隈隍隗隰邗邛邝邙邬邡邴邳邶邺邸邰郏郅邾郐郄郇郓郦郢郜郗" +
  "郛郫郯郾鄄鄢鄞鄣鄱鄯鄹酃酆刍奂劢劬劭劾哿勐勖勰叟燮矍廴凵凼鬯厶弁畚巯坌垩垡塾墼壅壑圩圬圪圳圹圮圯坜圻坂坩垅坫垆坼坻坨坭坶坳垭垤垌垲埏垧垴垓垠埕埘埚埙埒垸埴埯埸埤埝堋堍埽埭堀堞堙塄堠" +
  "塥塬墁墉墚墀馨鼙懿艹艽艿芏芊芨芄芎芑芗芙芫芸芾芰苈苊苣芘芷芮苋苌苁芩芴芡芪芟苄苎芤苡茉苷苤茏茇苜苴苒苘茌苻苓茑茚茆茔茕苠苕茜荑荛荜茈莒茼茴茱莛荞茯荏荇荃荟荀茗荠茭茺茳荦荥荨茛荩荬荪" +
  "荭荮莰荸莳莴莠莪莓莜莅荼莶莩荽莸荻莘莞莨莺莼菁萁菥菘堇萘萋菝菽菖萜萸萑萆菔菟萏萃菸菹菪菅菀萦菰菡葜葑葚葙葳蒇蒈葺蒉葸萼葆葩葶蒌蒎萱葭蓁蓍蓐蓦蒽蓓蓊蒿蒺蓠蒡蒹蒴蒗蓥蓣蔌甍蔸蓰蔹蔟蔺蕖" +
  "蔻蓿蓼蕙蕈蕨蕤蕞蕺瞢蕃蕲蕻薤薨薇薏蕹薮薜薅薹薷薰藓藁藜藿蘧蘅蘩蘖蘼廾弈夼奁耷奕奚奘匏尢尥尬尴扌扪抟抻拊拚拗拮挢拶挹捋捃掭揶捱捺掎掴捭掬掊捩掮掼揲揸揠揿揄揞揎摒揆掾摅摁搋搛搠搌搦搡摞" +
  "撄摭撖摺撷撸撙撺擀擐擗擤擢攉攥攮弋忒甙弑卟叱叽叩叨叻吒吖吆呋呒呓呔呖呃吡呗呙吣吲咂咔呷呱呤咚咛咄呶呦咝哐咭哂咴哒咧咦哓哔呲咣哕咻咿哌哙哚哜咩咪咤哝哏哞唛哧唠哽唔哳唢唣唏唑唧唪啧喏喵" +
  "啉啭啁啕唿啐唼唷啖啵啶啷唳唰啜喋嗒喃喱喹喈喁喟啾嗖喑啻嗟喽喾喔喙嗪嗷嗉嘟嗑嗫嗬嗔嗦嗝嗄嗯嗥嗲嗳嗌嗍嗨嗵嗤辔嘞嘈嘌嘁嘤嘣嗾嘀嘧嘭噘嘹噗嘬噍噢噙噜噌噔嚆噤噱噫噻噼嚅嚓嚯囔囗囝囡囵囫囹囿" +
  "圄圊圉圜帏帙帔帑帱帻帼帷幄幔幛幞幡岌屺岍岐岖岈岘岙岑岚岜岵岢岽岬岫岱岣峁岷峄峒峤峋峥崂崃崧崦崮崤崞崆崛嵘崾崴崽嵬嵛嵯嵝嵫嵋嵊嵩嵴嶂嶙嶝豳嶷巅彳彷徂徇徉後徕徙徜徨徭徵徼衢彡犭犰犴犷犸" +
  "狃狁狎狍狒狨狯狩狲狴狷猁狳猃狺狻猗猓猡猊猞猝猕猢猹猥猬猸猱獐獍獗獠獬獯獾舛夥飧夤夂饣饧饨饩饪饫饬饴饷饽馀馄馇馊馍馐馑馓馔馕庀庑庋庖庥庠庹庵庾庳赓廒廑廛廨廪膺忄忉忖忏怃忮怄忡忤忾怅怆" +
  "忪忭忸怙怵怦怛怏怍怩怫怊怿怡恸恹恻恺恂恪恽悖悚悭悝悃悒悌悛惬悻悱惝惘惆惚悴愠愦愕愣惴愀愎愫慊慵憬憔憧憷懔懵忝隳闩闫闱闳闵闶闼闾阃阄阆阈阊阋阌阍阏阒阕阖阗阙阚丬爿戕氵汔汜汊沣沅沐沔沌" +
  "汨汩汴汶沆沩泐泔沭泷泸泱泗沲泠泖泺泫泮沱泓泯泾洹洧洌浃浈洇洄洙洎洫浍洮洵洚浏浒浔洳涑浯涞涠浞涓涔浜浠浼浣渚淇淅淞渎涿淠渑淦淝淙渖涫渌涮渫湮湎湫溲湟溆湓湔渲渥湄滟溱溘滠漭滢溥溧溽溻溷" +
  "滗溴滏溏滂溟潢潆潇漤漕滹漯漶潋潴漪漉漩澉澍澌潸潲潼潺濑濉澧澹澶濂濡濮濞濠濯瀚瀣瀛瀹瀵灏灞宀宄宕宓宥宸甯骞搴寤寮褰寰蹇謇辶迓迕迥迮迤迩迦迳迨逅逄逋逦逑逍逖逡逵逶逭逯遄遑遒遐遨遘遢遛暹" +
  "遴遽邂邈邃邋彐彗彖彘尻咫屐屙孱屣屦羼弪弩弭艴弼鬻屮妁妃妍妩妪妣妗姊妫妞妤姒妲妯姗妾娅娆姝娈姣姘姹娌娉娲娴娑娣娓婀婧婊婕娼婢婵胬媪媛婷婺媾嫫媲嫒嫔媸嫠嫣嫱嫖嫦嫘嫜嬉嬗嬖嬲嬷孀尕尜孚孥" +
  "孳孑孓孢驵驷驸驺驿驽骀骁骅骈骊骐骒骓骖骘骛骜骝骟骠骢骣骥骧纟纡纣纥纨纩纭纰纾绀绁绂绉绋绌绐绔绗绛绠绡绨绫绮绯绱绲缍绶绺绻绾缁缂缃缇缈缋缌缏缑缒缗缙缜缛缟缡缢缣缤缥缦缧缪缫缬缭缯缰缱" +
  "缲缳缵幺畿巛甾邕玎玑玮玢玟珏珂珑玷玳珀珉珈珥珙顼琊珩珧珞玺珲琏琪瑛琦琥琨琰琮琬琛琚瑁瑜瑗瑕瑙瑷瑭瑾璜璎璀璁璇璋璞璨璩璐璧瓒璺韪韫韬杌杓杞杈杩枥枇杪杳枘枧杵枨枞枭枋杷杼柰栉柘栊柩枰栌" +
  "柙枵柚枳柝栀柃枸柢栎柁柽栲栳桠桡桎桢桄桤梃栝桕桦桁桧桀栾桊桉栩梵梏桴桷梓桫棂楮棼椟椠棹椤棰椋椁楗棣椐楱椹楠楂楝榄楫榀榘楸椴槌榇榈槎榉楦楣楹榛榧榻榫榭槔榱槁槊槟榕槠榍槿樯槭樗樘橥槲橄" +
  "樾檠橐橛樵檎橹樽樨橘橼檑檐檩檗檫猷獒殁殂殇殄殒殓殍殚殛殡殪轫轭轱轲轳轵轶轸轷轹轺轼轾辁辂辄辇辋辍辎辏辘辚軎戋戗戛戟戢戡戥戤戬臧瓯瓴瓿甏甑甓攴旮旯旰昊昙杲昃昕昀炅曷昝昴昱昶昵耆晟晔晁" +
  "晏晖晡晗晷暄暌暧暝暾曛曜曦曩贲贳贶贻贽赀赅赆赈赉赇赍赕赙觇觊觋觌觎觏觐觑牮犟牝牦牯牾牿犄犋犍犏犒挈挲掰搿擘耄毪毳毽毵毹氅氇氆氍氕氘氙氚氡氩氤氪氲攵敕敫牍牒牖爰虢刖肟肜肓肼朊肽肱肫肭" +
  "肴肷胧胨胩胪胛胂胄胙胍胗朐胝胫胱胴胭脍脎胲胼朕脒豚脶脞脬脘脲腈腌腓腴腙腚腱腠腩腼腽腭腧塍媵膈膂膑滕膣膪臌朦臊膻臁膦欤欷欹歃歆歙飑飒飓飕飙飚殳彀毂觳斐齑斓於旆旄旃旌旎旒旖炀炜炖炝炻烀" +
  "炷炫炱烨烊焐焓焖焯焱煳煜煨煅煲煊煸煺熘熳熵熨熠燠燔燧燹爝爨灬焘煦熹戾戽扃扈扉礻祀祆祉祛祜祓祚祢祗祠祯祧祺禅禊禚禧禳忑忐怼恝恚恧恁恙恣悫愆愍慝憩憝懋懑戆肀聿沓泶淼矶矸砀砉砗砘砑斫砭砜" +
  "砝砹砺砻砟砼砥砬砣砩硎硭硖硗砦硐硇硌硪碛碓碚碇碜碡碣碲碹碥磔磙磉磬磲礅磴礓礤礞礴龛黹黻黼盱眄眍盹眇眈眚眢眙眭眦眵眸睐睑睇睃睚睨睢睥睿瞍睽瞀瞌瞑瞟瞠瞰瞵瞽町畀畎畋畈畛畲畹疃罘罡罟詈罨" +
  "罴罱罹羁罾盍盥蠲钅钆钇钋钊钌钍钏钐钔钗钕钚钛钜钣钤钫钪钭钬钯钰钲钴钶钷钸钹钺钼钽钿铄铈铉铊铋铌铍铎铐铑铒铕铖铗铙铘铛铞铟铠铢铤铥铧铨铪铩铫铮铯铳铴铵铷铹铼铽铿锃锂锆锇锉锊锍锎锏锒锓" +
  "锔锕锖锘锛锝锞锟锢锪锫锩锬锱锲锴锶锷锸锼锾锿镂锵镄镅镆镉镌镎镏镒镓镔镖镗镘镙镛镞镟镝镡镢镤镥镦镧镨镩镪镫镬镯镱镲镳锺矧矬雉秕秭秣秫稆嵇稃稂稞稔稹稷穑黏馥穰皈皎皓皙皤瓞瓠甬鸠鸢鸨鸩鸪" +
  "鸫鸬鸲鸱鸶鸸鸷鸹鸺鸾鹁鹂鹄鹆鹇鹈鹉鹋鹌鹎鹑鹕鹗鹚鹛鹜鹞鹣鹦鹧鹨鹩鹪鹫鹬鹱鹭鹳疒疔疖疠疝疬疣疳疴疸痄疱疰痃痂痖痍痣痨痦痤痫痧瘃痱痼痿瘐瘀瘅瘌瘗瘊瘥瘘瘕瘙瘛瘼瘢瘠癀瘭瘰瘿瘵癃瘾瘳癍癞癔" +
  "癜癖癫癯翊竦穸穹窀窆窈窕窦窠窬窨窭窳衤衩衲衽衿袂袢裆袷袼裉裢裎裣裥裱褚裼裨裾裰褡褙褓褛褊褴褫褶襁襦襻疋胥皲皴矜耒耔耖耜耠耢耥耦耧耩耨耱耋耵聃聆聍聒聩聱覃顸颀颃颉颌颍颏颔颚颛颞颟颡颢" +
  "颥颦虍虔虬虮虿虺虼虻蚨蚍蚋蚬蚝蚧蚣蚪蚓蚩蚶蛄蚵蛎蚰蚺蚱蚯蛉蛏蚴蛩蛱蛲蛭蛳蛐蜓蛞蛴蛟蛘蛑蜃蜇蛸蜈蜊蜍蜉蜣蜻蜞蜥蜮蜚蜾蝈蜴蜱蜩蜷蜿螂蜢蝽蝾蝻蝠蝰蝌蝮螋蝓蝣蝼蝤蝙蝥螓螯螨蟒蟆螈螅螭螗螃螫" +
  "蟥螬螵螳蟋蟓螽蟑蟀蟊蟛蟪蟠蟮蠖蠓蟾蠊蠛蠡蠹蠼缶罂罄罅舐竺竽笈笃笄笕笊笫笏筇笸笪笙笮笱笠笥笤笳笾笞筘筚筅筵筌筝筠筮筻筢筲筱箐箦箧箸箬箝箨箅箪箜箢箫箴篑篁篌篝篚篥篦篪簌篾篼簏簖簋簟簪簦" +
  "簸籁籀臾舁舂舄臬衄舡舢舣舭舯舨舫舸舻舳舴舾艄艉艋艏艚艟艨衾袅袈裘裟襞羝羟羧羯羰羲籼敉粑粝粜粞粢粲粼粽糁糇糌糍糈糅糗糨艮暨羿翎翕翥翡翦翩翮翳糸絷綦綮繇纛麸麴赳趄趔趑趱赧赭豇豉酊酐酎酏" +
  "酤酢酡酰酩酯酽酾酲酴酹醌醅醐醍醑醢醣醪醭醮醯醵醴醺豕鹾趸跫踅蹙蹩趵趿趼趺跄跖跗跚跞跎跏跛跆跬跷跸跣跹跻跤踉跽踔踝踟踬踮踣踯踺蹀踹踵踽踱蹉蹁蹂蹑蹒蹊蹰蹶蹼蹯蹴躅躏躔躐躜躞豸貂貊貅貘貔" +
  "斛觖觞觚觜觥觫觯訾謦靓雩雳雯霆霁霈霏霎霪霭霰霾龀龃龅龆龇龈龉龊龌黾鼋鼍隹隼隽雎雒瞿雠銎銮鋈錾鍪鏊鎏鐾鑫鱿鲂鲅鲆鲇鲈稣鲋鲎鲐鲑鲒鲔鲕鲚鲛鲞鲟鲠鲡鲢鲣鲥鲦鲧鲨鲩鲫鲭鲮鲰鲱鲲鲳鲴鲵鲶鲷鲺" +
  "鲻鲼鲽鳄鳅鳆鳇鳊鳋鳌鳍鳎鳏鳐鳓鳔鳕鳗鳘鳙鳜鳝鳟鳢靼鞅鞑鞒鞔鞯鞫鞣鞲鞴骱骰骷鹘骶骺骼髁髀髅髂髋髌髑魅魃魇魉魈魍魑飨餍餮饕饔髟髡髦髯髫髻髭髹鬈鬏鬓鬟鬣麽麾縻麂麇麈麋麒鏖麝麟黛黜黝黠黟黢" +
  "黩黧黥黪黯鼢鼬鼯鼹鼷鼽鼾齄";
const pinyinSyllables =
  "a a ai ai ai ai ai ai ai ai ai ai ai ai ai an an an an an an an an an ang ang ang ao ao ao ao ao ao " +
  "ao ao ao ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba ba bai bai bai bai bai bai bai bai ban b" +
  "an ban ban ban ban ban ban ban ban ban ban ban ban ban bang bang bang bang bang bang bang bang bang " +
  "bang bang bang bao bao bao bao bo bao bao bao bao bao bao bao bao bao bao bao bao bei bei bei bei be" +
  "i bei bei bei bei bei bei bei bei bei bei ben ben ben ben beng beng beng beng beng beng bi bi bi bi " +
  "bi bi bi bi bi bi bi bi bi bi bi bi bi bi bi pi bi bi bi bi bian bian bian bian bian bian bian bian " +
  "bian bian bian bian biao biao biao biao bie bie bie bie bin bin bin bin bin bin bing bing bing bing " +
  "bing bing bing bing bing bo bo bo bo bo bo bo bo bo bo bo bo bo bo bo bo bo po bo bu bo bu bu bu bu " +
  "bu bu bu bu bu ca cai cai cai cai cai cai cai cai cai cai cai can can can can can can can cang cang " +
  "cang cang cang cao cao cao cao cao ce ce ce ce ce ceng ceng cha cha cha cha cha cha cha cha cha cha " +
  "cha chai chai chai chan can chan chan chan chan chan chan chan chan chang chang chang chang chang zh" +
  "ang chang chang chang chang chang chang chang chao chao chao chao chao chao chao chao chao che che c" +
  "he che che che chen chen chen chen chen chen chen chen chen chen cheng cheng cheng cheng cheng cheng" +
  " cheng cheng cheng cheng cheng cheng cheng cheng cheng chi chi chi shi chi chi chi chi chi chi chi c" +
  "hi chi chi chi chi chong chong chong chong chong chou chou chou chou chou chou chou chou chou chou c" +
  "hou chou chu chu chu chu chu chu chu chu chu chu chu chu chu chu chu chu chuai chuan chuan chuan chu" +
  "an chuan chuan chuan chuang chuang chuang chuang chuang chuang chui chui chui chui chui chun chun ch" +
  "un chun chun chun chun chuo chuo ci ci ci ci ci ci ci ci ci ci ci ci cong cong cong cong cong cong c" +
  "ou cu cu cu cu cuan cuan cuan cui cui cui cui cui cui cui cui cun cun cun cuo cuo cuo cuo cuo cuo da" +
  " da da da da da dai dai dai dai dai dai dai dai dai dai dai dai dan dan dan dan dan dan dan dan dan " +
  "dan dan dan dan dan dan dang dang dang dang dang dao dao dao dao dao dao dao dao dao dao dao dao de " +
  "de de deng deng deng deng deng deng deng di di di di di di di di di di di di de di di di di di di di" +
  "an dian dian dian dian dian dian dian dian dian dian dian dian dian dian dian diao diao diao diao di" +
  "ao diao diao diao diao die die die die die die die ding ding ding ding ding ding ding ding ding diu " +
  "dong dong dong dong dong dong dong dong dong dong dou dou dou dou dou dou dou dou du du du du du du " +
  "du du du du du du du du duan duan duan duan duan duan dui dui dui dui dun dun dun dun dun dun dun du" +
  "n dun duo duo duo duo duo duo duo duo duo duo duo duo e e e e e e e e e e e e e en er er er er er er" +
  " er er fa fa fa fa fa fa fa fa fan fan fan fan fan fan fan fan fan fan fan fan fan fan fan fan fan f" +
  "ang fang fang fang fang fang fang fang fang fang fang fei fei fei fei fei fei fei fei fei fei fei fe" +
  "i fen fen fen fen fen fen fen fen fen fen fen fen fen fen fen feng feng feng feng feng feng feng fen" +
  "g feng feng feng feng feng feng feng fu fou fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu" +
  " fu fu fu fu fu pu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu fu ga ga gai gai gai gai" +
  " gai gai gan gan gan gan gan gan gan gan gan gan gan gang gang gang gang gang gang gang gang gang ga" +
  "o gao gao gao gao gao gao gao gao gao ge ge ge ge ge ge ge ge ge ge ge ha ge ge ge ge ge gei gen gen" +
  " geng geng geng geng geng geng geng gong gong gong gong gong gong gong gong gong gong gong gong gong" +
  " gong gong gou gou gou gou gou gou gou gou gou gu gu gu gu gu gu gu gu gu gu gu gu gu gu gu gu gu gu" +
  " gua gua gua gua gua gua guai guai guai guan guan guan guan guan guan guan guan guan guan guan guang" +
  " guang guang gui gui gui gui gui gui gui gui gui gui gui gui gui gui gui gui gun gun gun guo guo guo" +
  " guo guo guo ha hai hai hai hai hai hai hai han han han han han han han han han han han han han han " +
  "han han han han han hang hang hang hao hao hao hao hao hao hao hao hao he he he he he he he he he he" +
  " hao he he he he he he he hei hei hen hen hen hen heng heng heng heng heng hong hong hong hong hong " +
  "hong hong hong hong hou hou hou hou hou hou hou hu hu hu hu hu hu hu hu hu hu hu hu hu hu hu hu hu h" +
  "u hua hua hua hua hua hua hua hua hua huai huai huai huai huai huan huan huan hai huan huan huan hua" +
  "n huan huan huan huan huan huan huang huang huang huang huang huang huang huang huang huang huang hu" +
  "ang huang huang hui hui hui hui hui hui hui hui hui hui hui hui hui hui hui hui hui hui hui hui hui " +
  "hun hun hun hun hun hun huo huo huo huo huo huo huo huo huo huo ji ji ji ji ji ji ji ji ji ji ji ji " +
  "ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji ji j" +
  "i ji ji ji ji ji ji ji jia jia jia jia jia jia jia jia jia jia jia jia jia jia jia jia jia jian jian" +
  " jian jian jian jian jian jian jian jian jian jian jian jian jian jian jian jian jian jian jian jian" +
  " jian jian kan jian jian jian jian jian jian jian jian jian jian jian jian jian jian jian jiang jian" +
  "g jiang jiang jiang jiang jiang jiang jiang jiang jiang jiang jiang jiao jiao jiao jiao jiao jiao ji" +
  "ao jiao jiao jiao jue jiao jiao jiao jiao jiao jiao jiao jiao jiao jiao jiao jiao jiao jiao jiao jia" +
  "o jiao jie jie jie jie jie jie jie jie jie ju jie jie jie jie jie jie jie jie jie ji jie jie jie jie" +
  " jie jie jie jin jin jin jin jin jin jin jin jin jin jin jin jin jin jin jin jin jin jin jin jing ji" +
  "ng jing jing jing jing jing jing jing jing jing jing jing jing jing jing jing jing jing jing jing ji" +
  "ng jing jing jing jiong jiong jiu jiu jiu jiu jiu jiu jiu jiu jiu jiu jiu jiu jiu jiu jiu jiu jiu ju" +
  " ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju ju juan juan juan juan juan ju" +
  "an juan jue jue jue jue jue jue jue jue jue jue jun jun jun jun jun jun jun jun jun jun jun ka ka ka" +
  " ge kai kai kai kai kai kan kan kan kan kan kan kang kang kang kang kang kang kang kao kao kao kao k" +
  "e ke ke ke ke ke ke ke hai ke ke ke ke ke ke ken ken ken ken keng keng kong kong kong kong kou kou k" +
  "ou kou ku ku ku ku ku ku ku kua kua kua kua kua kuai kuai kuai kuai kuan kuan kuang kuang kuang kuan" +
  "g kuang kuang kuang kuang kui kui kui kui kui kui kui gui kui kui kui kun kun kun kun kuo kuo kuo ku" +
  "o la la la la la la la lai lai lai lan lan lan lan lan lan lan lan lan lan lan lan lan lan lan lang " +
  "lang lang lang lang lang lang lao lao lao lao lao lao lao lao lao lei le lei lei lei lei lei lei lei" +
  " lei le lei lei leng leng leng li li li li li li li li li li li li li li li li li li li li li li li " +
  "li li li li li li li li li li li lia lian lian lian lian lian lian lian lian lian lian lian lian lia" +
  "n lian liang liang liang liang liang liang liang liang liang liang liang liao liao liao liao liao li" +
  "ao liao lao le liao liao liao liao lie lie lie lie lie lin lin lin lin lin lin lin lin lin lin lin l" +
  "in ling ling ling ling ling ling ling ling ling ling ling ling ling ling liu liu liu liu liu liu liu" +
  " liu liu liu liu long long long long long long long long long lou lou lou lou lou lou lu lu lu lu lu" +
  " lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu lu luan luan lu" +
  "an luan luan luan lue lue lun lun lun lun lun lun lun luo luo luo luo luo luo luo luo luo luo luo lu" +
  "o ma ma ma ma ma ma ma ma ma mai mai mai mai mai mai man man man man man man man man man mang mang m" +
  "ang mang mang mang mao mao mao mao mao mao mao mao mao mao mao mao me mei mei mei mei mei mei mei me" +
  "i mei mei mei mei mei mei mei mei men men men meng meng meng meng meng meng meng meng mi mi mi mi mi" +
  " mi mi mi mi mi mi mi mi mi mian mian mian mian mian mian mian mian mian miao miao miao miao miao mi" +
  "ao miao miao mie mie min min min min min min ming ming ming ming ming ming miu mo mo mo mo mo mo mo " +
  "mo mo mo mo mo mo mo mo mo mo mou mou mou mu mu mu mu mu mu mu mu mu mu mu mu mu mu mu na na na na n" +
  "a na na nai nai nai nai nai nan nan nan nang nao nao nao nao nao ne nei nei nen neng ni ni ni ni ni " +
  "ni ni ni ni ni ni nian nian nian nian nian nian nian niang niang niao niao nie nie nie nie nie nie n" +
  "ie nin ning ning ning ning ning ning niu niu niu niu nong nong nong nong nu nu nu nu nuan nue nue nu" +
  "o nuo nuo nuo o ou ou ou ou ou ou ou pa pa pa pa pa pa pai pai pai pai pai pai pan pan pan pan pan p" +
  "an pan pan pang pang pang pang pang pao pao pao pao pao pao pao pei pei pei pei pei pei pei pei pei " +
  "pen pen peng peng peng peng peng peng peng peng peng peng peng peng peng peng pi pi pi pi pi pi pi p" +
  "i pi pi pi pi pi pi pi pi pi pian pian pian pian piao piao piao piao pie pie pin pin pin pin pin pin" +
  "g ping ping ping ping ping ping ping ping po po po po po po po po pou pu pu pu pu pu pu pu bu pu pu " +
  "pu pu pu pu pu qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi qi q" +
  "i qi qi qi qi qi qi qi qia qia qia qian qian qian qian qian qian qian qian qian qian qian qian qian " +
  "qian qian qian qian qian qian qian qian qian qiang qiang qiang qiang qiang qiang qiang qiang qiao qi" +
  "ao qiao qiao qiao qiao qiao qiao qiao qiao qiao qiao qiao qiao qiao qie jia qie qie qie qin qin qin " +
  "qin qin qin qin qin qin qin qin qing qing qing qing qing qing qing qing qing qing qing qing qing qio" +
  "ng qiong qiu qiu qiu qiu qiu qiu qiu qiu qu qu qu qu qu qu qu qu qu qu qu qu qu quan quan quan quan " +
  "quan quan quan quan quan quan quan que gui que que que que que que qun qun ran ran ran ran rang rang" +
  " rang rang rang rao rao rao re re ren ren ren ren ren ren ren ren ren ren reng reng ri rong rong ron" +
  "g rong rong rong rong rong rong rong rou rou rou ru ru ru ru ru ru ru ru ru ru ruan ruan rui rui rui" +
  " run run ruo ruo sa sa sa sai sai sai sai san san san san sang sang sang sao sao sao sao se se se se" +
  "n seng sha sha sha sha sha sha sha sha sha shai shai shan shan shan shan shan shan shan shan shan sh" +
  "an shan shan shan shan shan shan shang shang shang shang shang shang shang shang shao shao shao shao" +
  " shao shao shao shao shao shao shao she she she she she she she she she she she she shen shen shen s" +
  "hen shen shen shen shen shen shen shen shen shen shen shen shen sheng sheng sheng sheng sheng sheng " +
  "sheng sheng sheng sheng sheng shi shi shi shi shi shi shi shi shi shi shi shi shen shi shi shi shi s" +
  "hi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi shi s" +
  "hi shi shi shi shi shou shou shou shou shou shou shou shou shou shou shu shu shu shu shu shu shu shu" +
  " shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu shu" +
  " shua shua shuai shuai shuai shuai shuan shuan shuang shuang shuang shei shui shui shui shun shun sh" +
  "un shun shuo shuo shuo shuo si si si si si si si si si si si si ci shi si si song song song song son" +
  "g song song song sou sou sou sou su su su su su su su su su su su su suan suan suan sui sui sui sui " +
  "sui sui sui sui sui sui sui sun sun sun suo suo suo suo suo suo suo suo ta ta ta ta ta ta ta ta ta t" +
  "ai tai tai tai tai tai tai tai tai tan tan tan tan tan tan tan tan tan tan tan tan tan tan tan tan t" +
  "an tan tang tang tang tang tang tang tang tang tang tang tang tang tang tao tao tao tao tao tao tao " +
  "tao tao tao tao te teng teng teng teng ti ti ti ti ti ti ti ti ti ti ti ti ti ti ti tian tian tian t" +
  "ian tian tian tian tian tiao tiao tiao tiao tiao tie tie tie ting ting ting ting ting ting ting ting" +
  " ting ting tong tong tong tong tong tong tong tong tong tong tong tong tong tou tou tou tou tu tu tu" +
  " tu tu tu tu tu tu tu tu tuan tuan tui tui tui tui tui tui tun tun tun tuo tuo tuo tuo tuo tuo tuo t" +
  "uo tuo ta tuo wa wa wa wa wa wa wa wai wai wan wan wan wan wan wan wan wan wan wan wan wan wan wan w" +
  "an wan wan wang wang wang wang wang wang wang wang wang wang wei wei wei wei wei wei wei wei wei wei" +
  " wei wei wei wei wei wei wei wei wei wei wei wei wei wei wei wei wei wei wei wei wei wei wei wen wen" +
  " wen wen wen wen wen wen wen wen weng weng weng wo wo wo wo wo wo wo wo wo wu wu wu wu wu wu wu wu w" +
  "u wu wu wu wu wu wu wu wu wu wu wu wu wu wu wu wu wu wu wu wu xi xi xi xi xi xi xi xi xi xi xi xi xi" +
  " xi xi xi xi xi xi xi xi xi xi xi xi xi xi xi xi xi xi xi xi xi xi xia xia xia xia xia xia xia xia x" +
  "ia xia sha xia xia xian xian xian xian xian xian xian xian xian xian xian xian xian xian xian xian x" +
  "ian xian xian xian xian xian xian xian xian xian xiang xiang xiang xiang xiang xiang xiang xiang xia" +
  "ng xiang xiang xiang xiang xiang xiang xiang xiang xiang xiang xiang xiao xiao xiao xue xiao xiao xi" +
  "ao xiao xiao xiao xiao xiao xiao xiao xiao xiao xiao xiao xie xie xie xie xie xie xie xie xie xie xi" +
  "e xie xie xie xie xie xie xie xie xie xie xin xin xin xin xin xin xin xin xin xin xing xing xing xin" +
  "g xing xing xing xing xing xing xing xing xing xing xing xiong xiong xiong xiong xiong xiong xiong x" +
  "iu xiu xiu xiu xiu xiu xiu xiu xiu xu xu xu xu xu xu xu xu xu xu xu xu xu chu xu xu xu xu xu xuan xu" +
  "an xuan xuan xuan xuan xuan xuan xuan xuan xue xue xue xue xue xue xun xun xun xun xun xun xun xun x" +
  "un xun xun xun xun xun ya ya ya ya ya ya ya ya ya ya ya ya ya ya ya ya yan yan yan yan yan yan yan y" +
  "an yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan yan y" +
  "an yang yang yang yang yang yang yang yang yang yang yang yang yang yang yang yang yang yao yao yao " +
  "yao yao yao yao yao yao yao yao yao yao yao yao ye ye ye ye ye ye ye ye ye ye ye ye ye ye ye yi yi y" +
  "i yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi" +
  " yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yi yin yin yin yin yin yin yin yin yin yin yin yin " +
  "yin yin yin yin ying ying ying ying ying ying ying ying ying ying ying ying ying ying ying ying ying" +
  " ying yo yong yong yong yong yong yong yong yong yong yong yong yong yong yong yong you you you you " +
  "you you you you you you you you you you you you you you you you yu yu yu yu yu yu yu yu yu yu yu yu " +
  "yu yu yu yu yu yu yu yu yu yu yu yu yu yu yu yu yu xu yu yu yu yu yu yu yu yu yu yu yu yu yu yu yu y" +
  "uan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan yuan y" +
  "ue yue yue yue yao yue yue yue yue yue yun yun yun yun yun yun yun yun yun yun yun yun za za za zai " +
  "zai zai zai zai zai zai zan zan zan zan zang zang zang zao zao zao zao zao zao zao zao zao zao zao z" +
  "ao zao zao ze ze ze ze zei zen zeng zeng ceng zeng zha zha zha zha ya zha zha zha zha zha za zha zha" +
  " zha zhai zhai zhai zhai zhai zhai zhan zhan zhan zhan zhan zhan zhan nian zhan zhan zhan zhan zhan " +
  "zhan zhan zhan zhan zhang zhang zhang zhang zhang zhang zhang zhang zhang zhang zhang zhang zhang zh" +
  "ang zhang zhao zhao zhao zhao zhao zhao zhao zhao zhao zhao zhe zhe zhe zhe zhe zhe zhe zhe zhe zhe " +
  "zhen zhen zhen zhen zhen zhen zhen zhen zhen zhen zhen zhen zhen zhen zhen zhen zheng zheng zheng zh" +
  "eng zheng zheng zheng zheng zheng zheng zheng zheng zheng zheng zheng zhi zhi zhi zhi zhi zhi zhi zh" +
  "i zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zh" +
  "i zhi zhi zhi zhi zhi zhi zhi zhi zhi zhi zhong zhong zhong zhong zhong zhong zhong zhong zhong zhon" +
  "g zhong zhou zhou zhou zhou zhou zhou zhou zhou zhou zhou zhou zhou zhou zhou zhu zhu zhu zhu zhu zh" +
  "u zhu zhu zhu zhu zhu zhu zhu zhu zhu zhe zhu zhu zhu zhu zhu zhu zhu zhu zhu zhu zhua zhao zhuai zh" +
  "uan zhuan zhuan zhuan zhuan zhuan zhuang zhuang zhuang zhuang zhuang zhuang zhuang chui zhui zhui zh" +
  "ui zhui zhui zhun zhun zhuo zhuo zhuo zhuo zuo zhuo zhuo zhuo zhe zhuo zhuo zi zi zi zi zi zi zi zi " +
  "zi zi zi zi zi zi zi zong zong zong zong zong zong zong zou zou zou zou zu zu zu zu zu zu zu zu zuan" +
  " zuan zui zui zui zui zun zun zuo zuo zuo zha zuo zuo zuo zuo chu ji wu gai nian sa pi gen cheng ge " +
  "nao e gun yu pie bi tuo yao yao zhi di xin yin kui yu gao tao zhu ji nai mie ji qi mi bei se gu ze s" +
  "he cuo yan jue si ye yan fang po gui kui bian ze gua you dao yi wen jing ku gui kai la ji shan wan k" +
  "uai piao jue qiao huo yi jiong wang ren ding zhang le sa ge mu ren yu pi ya wa wu chang cang kang zh" +
  "u ning ka you yi gou tong tuo ni jia ji er you kua kan zhu yi tiao chai jiao nong mou chou yan li qi" +
  "u li yu ping yong qi feng qian ruo pai zhuo shu luo wo bi ti guan kong ju fen yan xie ji wei zong lo" +
  "u tang bin nuo chi xi jing jian jiao jiu tong xuan dan tong tun she qian zu yue cuan di xi xun hong " +
  "guo chan kui bao pu hong fu fu su si tou yan bo gun mao xie luan pou bing ying luo lei bing hu lie x" +
  "ian song mi zhong ming yan jie hong shan ou ju ne gu he di zhao qu yi kuang lei gua ji hui shen gou " +
  "quan zheng hun xu qiao gao kuang ei zou zhuo wei yu shen chan sui chen jian xue ye e yu xuan an di z" +
  "i pian mo dang su shi mi zhe jian zen qiao jue yan zhan chen jie jin fu wu qian jing ban dian zuo be" +
  "i xing gai zhi nie zou chui pi wei huang kui xi han qiong kuang mang wu fang bing pi bei ye di tai j" +
  "ia zhi zhu kuai qie huan yun li ying gao xi fu pi tan yan juan yan yin zhang po shan zou ling feng c" +
  "hu huan mai qu shao he ge meng xu xie sou xie jue yin qian dang chang si bian ben qiu ben e fa shu j" +
  "i yong he wei wu ge zhen kuang pi yi li qi ban gan long dian lu che chi tuo ni mu ao ya die dong kai" +
  " shan shang nao gai yin cheng shi guo xun lie yuan zhi an yi pi nian peng tu sao dai ku die yin leng" +
  " hou ge yuan man yong liang chi xin pi yi cao jiao nai du qian ji wan qiong qi xiang fu yan yun fei " +
  "ji li e ju pi zhi rui xian chang cong qin wu qian qi shan bian zhu kou yi mo gan pie long ba mu ju r" +
  "an qing chi fu ling niao yin mao ying qiong min shao qian ti rao bi ci ju tong hui zhu ting qiao fu " +
  "ren xing quan hui xun ming ji jiao chong jiang luo xing xun gen jin mai sun hong zhou kan bi shi wo " +
  "you e mei you li tu xian fu sui you di shen guan lang ying chun jing qi xi song jin nai qi ba shu ch" +
  "ang tie yu huan bi fu tu dan cui yan ju dang jian wan ying gu han qia feng ren xiang wei chan kai qi" +
  " kui xi e bao pa ting lou pai xuan jia zhen shi ru mo en bei weng hao ji li bang jian shuo lang ying" +
  " yu su meng dou xi lian cu lin qu kou xu liao hui xun jue rui zui ji meng fan qi hong xie hong wei y" +
  "i weng sou bi hao tai ru xun xian gao li huo qu heng fan nie mi gong yi kuang lian da yi xi zang pao" +
  " you liao ga gan shou men tuan chen fu pan ao jie jiao za yi lu jun tian ye ai na ji guai bai ju pou" +
  " lie qian guan die zha ya qin yu an xuan bing kui yuan shu en chuai jian shuo zhan nuo sang luo ying" +
  " zhi han zhe xie lu zun cuan gan huan pi xing zhuo huo zuan nang yi te dai shi bu chi ji kou dao le " +
  "zha ya yao fu wu yi dai li e bi bei guo qin yin za ka ga gu ling dong ning duo nao you si kuang ji s" +
  "hen hui da lie yi xiao bi ci guang hui xiu yi pai kuai duo ji mie mi zha nong gen mou ma chi lao gen" +
  "g wu zha suo zao xi zuo ji feng ze nuo miao lin zhuan zhao tao hu cui sha yo dan bo ding lang li shu" +
  "a chuai die da nan li kui jie yong kui jiu sou yin chi jie lou ku o hui qin ao su du ke nie he chen " +
  "suo ge a n hao die ai ai suo hai tong chi pei lei cao piao qi ying beng sou di mi peng jue liao pu c" +
  "huai jiao o qin lu ceng deng hao jin jue yi sai pi ru ca huo nang wei jian nan lun hu ling you yu qi" +
  "ng yu huan wei zhi pei tang chou ze guo wei wo man zhang fu fan ji qi qian qi qu ya xian ao cen lan " +
  "ba hu ke dong jia xiu dai gou mao min yi dong jiao xun zheng lao lai song yan gu xiao guo kong jue r" +
  "ong yao wai zai wei yu cuo lou zi mei sheng song ji zhang lin deng bin yi dian chi fang cu xun yang " +
  "hou lai xi chang huang yao zhi jiao qu shan quan qiu an guang ma niu yun xia pao fei rong kuai shou " +
  "sun bi juan li yu xian yin suan yi guo luo ni she cu mi hu cha wei wei mei nao zhang jing jue liao x" +
  "ie xun huan chuan huo sun yin zhi shi tang tun xi ren yu chi yi xiang bo yu hun cha sou mo xiu jin s" +
  "an zhuan nang pi wu gui pao xiu xiang tuo an yu bi geng ao jin chan xie lin ying xin dao cun chan wu" +
  " zhi ou chong wu kai chang chuang song bian niu hu chu peng da yang zuo ni fu chao yi yi tong yan ce" +
  " kai xun ke yun bei song qian kui kun yi ti quan qie xing fei chang wang chou hu cui yun kui e leng " +
  "zhui qiao bi su qian yong jing qiao chong chu lin meng tian hui shuan yan wei hong min kang ta lu ku" +
  "n jiu lang yu chang xi wen hun e qu que he tian que han qiang pan qiang shui qi si cha feng yuan mu " +
  "mian dun mi gu bian wen hang wei le gan shu long lu yang si tuo ling mao luo xuan pan tuo hong min j" +
  "ing huan wei lie jia zhen yin hui zhu ji xu hui tao xun jiang liu hu xun ru su wu lai wei zhuo juan " +
  "cen bang xi mei huan zhu qi xi song du zhuo pi mian gan fei cong shen guan lu shuan xie yan mian jia" +
  "o sou huang xu pen jian xuan wo mei yan qin ke she mang ying pu li ru ta hun bi xiu fu tang pang min" +
  "g huang ying xiao lan cao hu luo huan lian zhu yi lu xuan gan shu si shan shao tong chan lai sui li " +
  "dan chan lian ru pu bi hao zhuo han xie ying yue fen hao ba mian gui dang mi you chen ning qian qian" +
  " wu liao qian huan jian jian chuo ya wu jiong ze yi er jia jing dai hou pang bu li qiu xiao ti qun k" +
  "ui wei huan lu chuan huang qiu xia ao gou ta liu xian lin ju xie miao sui la ji hui tuan zhi kao zhi" +
  " ji e can xi ju chan jing nu mi fu bi yu che shuo fei yan wu yu bi jin zi gui niu yu si da zhou shan" +
  " qie ya rao shu luan jiao pin cha li ping wa xian suo di wei e jing biao jie chang bi chan nu ao yua" +
  "n ting wu gou mo pi ai pin chi li yan qiang piao chang lei zhang xi shan bi niao ma shuang ga ga fu " +
  "nu zi jie jue bao zang si fu zou yi nu dai xiao hua pian li qi ke zhui can zhi wu ao liu shan biao c" +
  "ong chan ji xiang si yu zhou ge wan kuang yun pi shu gan xie fu zhou fu chu dai ku hang jiang geng x" +
  "iao ti ling qi fei shang gun duo shou liu quan wan zi ke xiang ti miao hui si bian gou zhui min jin " +
  "zhen ru gao li yi jian bin piao man lei mou sao xie liao zeng jiang qian qiao huan zuan yao ji chuan" +
  " zai yong ding ji wei bin wen jue ke long dian dai po min jia er gong xu ya hang yao luo xi hui lian" +
  " qi ying qi hu kun yan cong wan chen ju mao yu yuan xia nao ai tang jin huang ying cui cong xuan zha" +
  "ng pu can qu lu bi zan wen wei yun tao wu biao qi cha ma li pi miao yao rui jian chu cheng cong xiao" +
  " fang pa zhu nai zhi zhe long jiu ping lu xia xiao you zhi tuo zhi ling gou di li duo cheng kao lao " +
  "ya rao zhi zhen guang qi ting gua jiu hua heng gui jie luan juan an xu fan gu fu jue zi suo ling chu" +
  " fen du qian zhao luo chui liang guo jian di ju zou shen nan zha lian lan ji pin ju qiu duan chui ch" +
  "en lu cha ju xuan mei ying zhen fei ta sun xie gao cui gao shuo bin rong zhu xie jin qiang qi chu ta" +
  "ng zhu hu gan yue qing tuo jue qiao qin lu zun xi ju yuan lei yan lin bo cha you ao mo cu shang tian" +
  " yun lian piao dan ji bin yi ren e gu ke lu zhi yi zhen hu li yao shi zhi quan lu zhe nian wang chuo" +
  " zi cou lu lin wei jian qiang jia ji ji kan deng gai jian zang ou ling bu beng zeng pi pu ga la gan " +
  "hao tan gao ze xin yun jiong he zan mao yu chang ni qi cheng ye chao yan hui bu han gui xuan kui ai " +
  "ming tun xun yao xi nang ben shi kuang yi zhi zi gai jin zhen lai qiu ji dan fu chan ji xi di yu gou" +
  " jin qu jian jiang pin mao gu wu gu ji ju jian pian kao qie sa bai ge bai mao mu cui jian san shu ch" +
  "ang lu pu qu pie dao xian chuan dong ya yin ke yun pu chi jiao du die you yuan guo yue wo rong huang" +
  " jing ruan tai gong zhun na yao qian long dong ka lu jia shen zhou zuo gua zhen qu zhi jing guang do" +
  "ng yan kuai sa hai pian zhen mi tun luo cuo pao wan niao jing yan fei yu zong ding jian cou nan mian" +
  " wa e shu cheng ying ge lu bin teng zhi chuai gu meng sao shan lian lin yu xi yi sha xin she biao sa" +
  " ju sou biao biao shu gou gu hu fei ji lan yu pei mao zhan jing ni liu yi yang wei dun qiang shi hu " +
  "zhu xuan tai ye yang wu han men chao yan hu yu wei duan bao xuan bian tui liu man shang yun yi yu fa" +
  "n sui xian jue cuan biao dao xu xi li hu jiong hu fei shi si xian zhi qu hu fu zuo mi zhi ci zhen ti" +
  "ao qi chan xi zhuo xi rang te tan dui jia hui nu nen yang zi que qian min te qi dui mao men gang yu " +
  "yu da xue miao ji gan dang huo che dun ya zhuo bian feng fa ai li long zha tong di la tuo fu xing ma" +
  "ng xia qiao zhai dong nao ge wo qi dui bei ding chen du jie di xuan bian zhe gun sang qing qu dun de" +
  "ng jiang ca meng bo kan zhi fu fu xu mian kou dun miao dan sheng yuan yi sui zi chi mou lai jian di " +
  "suo ya ni sui pi rui sou kui mao ke ming piao cheng kan lin gu ting bi quan tian fan zhen she wan tu" +
  "an fu gang gu li yan pi lan li ji zeng he guan juan jin ga yi po zhao liao tu chuan shan men chai nu" +
  " bu tai ju ban qian fang kang tou huo ba yu zheng gu ke po bu bo yue mu tan dian shuo shi xuan ta bi" +
  " ni pi duo kao lao er you cheng jia nao ye dang diao yin kai zhu ding diu hua quan ha sha diao zheng" +
  " se chong tang an ru lao lai te keng zeng li gao e cuo lue liu kai jian lang qin ju a qiang nuo ben " +
  "de ke kun gu huo pei juan tan zi qie kai si e cha sou huan ai lou qiang fei mei mo ge juan na liu yi" +
  " jia bin biao tang man luo yong zu xuan di chan jue pu lu dui lan pu cuan qiang deng huo zhuo yi cha" +
  " biao zhong shen cuo zhi bi zi mo shu lu ji fu lang ke ren zhen ji se nian fu rang gui jiao hao xi p" +
  "o die hu yong jiu yuan bao zhen gu dong lu qu chi si er zhi gua xiu luan bo li gu yu xian ti wu miao" +
  " an bei chun hu e ci mei wu yao jian ying zhe liu liao jiao jiu yu hu lu guan ne ding jie li shan li" +
  " you gan ke dan zha pao zhu xuan jia ya yi zhi lao wu cuo xian sha zhu fei gu wei yu yu dan la yi ho" +
  "u chai lou jia sao chi mo ban ji huang biao luo ying zhai long yin chou ban lai yi dian pi dian qu y" +
  "i song xi qiong zhun bian yao tiao dou ke yu xun ju yu yi cha na ren jin mei pan dang qia ge ken lia" +
  "n cheng lian jian biao chu ti bi ju duo da bei bao lu bian lan chi zhe qiang ru pan pi xu jun cun ji" +
  "n lei zi chao si huo lao tang ou lou jiang nou mo die ding dan ling ning gua kui ao tan han qi hang " +
  "jie he ying ke han e zhuan nie man sang hao ru pin hu qian qiu ji chai hui ge meng fu pi rui xian ha" +
  "o jie gong dou yin chi han gu he li you ran zha qiu ling cheng you qiong jia nao zhi si qu ting kuo " +
  "qi jiao yang mou shen zhe shao wu li chu fu qiang qing qi xi yu fei guo guo yi pi tiao quan wan lang" +
  " meng chun rong nan fu kui ke fu sou yu you lou qiu bian mao qin ao man mang ma yuan xi chi tang pan" +
  "g shi huang cao piao tang xi xiang zhong zhang shuai mao peng hui pan shan huo meng chan lian mie li" +
  " du qu fou ying qing xia shi zhu yu ji du ji jian zhao zi hu qiong po da sheng ze gou li si tiao jia" +
  " bian chi kou bi xian yan quan zheng yun shi gang pa shao xiao qing ze qie zhu ruo qian tuo bi dan k" +
  "ong yuan xiao zhen kui huang hou gou fei li bi chi su mie dou lu duan gui dian zan deng bo lai zhou " +
  "yu yu chong xi nie nu chuan shan yi bi zhong ban fang ge lu zhu ze xi shao wei meng shou cao chong m" +
  "eng qin niao jia qiu sha bi di qiang suo jie tang xi xian mi ba li tiao xi zi can lin zong san hou z" +
  "an ci xu rou qiu jiang gen ji yi ling xi zhu fei jian pian he yi mi zhi qi qi yao dao fu qu jiu ju l" +
  "ie zi zan nan zhe jiang shi ding gan zhou yi gu cu tuo xian ming zhi yan shai cheng tu lei kun pei h" +
  "u ti xu hai tang lao bu jiao xi ju li xun shi cuo dun qiong xue cu bie bao ta jian fu qiang zhi fu s" +
  "han li tuo jia bo tai kui qiao bi xian xian ji jiao liang ji chuo huai chi zhi dian bo zhi jian die " +
  "chuai zhong ju duo cuo pian rou nie man qi chu jue pu fan cu zhu lin chan lie zuan xie zhi diao mo x" +
  "iu mo pi hu jue shang gu zi gong su zhi zi qing jing yu li wen ting ji pei fei sha yin ai xian mai c" +
  "hen ju bao tiao zi ken yu chuo wo mian yuan tuo zhui sun juan ju luo qu chou qiong luan wu zan mou a" +
  "o liu bei xin you fang ba ping nian lu su fu hou tai gui jie wei er ji jiao xiang xun geng li lian j" +
  "ian shi tiao gun sha huan ji qing ling zou fei kun chang gu ni nian diao shi zi fen die e qiu fu hua" +
  "ng bian sao ao qi ta guan yao le biao xue man min yong gui shan zun li da yang da qiao man jian ju r" +
  "ou gou bei jie tou ku gu di hou ge ke bi lou qia kuan bin du mei ba yan liang xiao wang chi xiang ya" +
  "n tie tao yong biao kun mao ran tiao ji zi xiu quan jiu bin huan lie mo hui mi ji jun zhu mi qi ao s" +
  "he lin dai chu you xia yi qu du li qing can an fen you wu yan xi qiu han zha";
let pinyinMap = null;
function chinesePinyin(char) {
  if (!pinyinMap) {
    const syllables = pinyinSyllables.split(' ');
    pinyinMap = new Map([...pinyinChars].map((c, i) => [c, syllables[i]]));
    for (const [c, s] of Object.entries({ '隊': 'dui', '聯': 'lian', '體': 'ti', '會': 'hui', '樂': 'le', '國': 'guo', '際': 'ji', '蘭': 'lan', '馬': 'ma', '達': 'da', '倫': 'lun', '敦': 'dun', '漢': 'han', '堡': 'bao', '慕': 'mu', '尼': 'ni', '羅': 'luo', '裡': 'li', '裏': 'li', '門': 'men', '開': 'kai', '關': 'guan', '東': 'dong', '西': 'xi', '南': 'nan', '北': 'bei', '島': 'dao', '鎮': 'zhen', '港': 'gang', '城': 'cheng', '盃': 'bei', '賽': 'sai', '級': 'ji', '員': 'yuan', '場': 'chang', '館': 'guan', '區': 'qu', '縣': 'xian', '省': 'sheng', '市': 'shi', '州': 'zhou', '府': 'fu', '宮': 'gong', '廟': 'miao', '橋': 'qiao', '灣': 'wan', '灘': 'tan', '嶼': 'yu' })) pinyinMap.set(c, s);
  }
  return pinyinMap.get(char) ?? '';
}
const hanChar = /[\u3400-\u9fff]/;
export function englishDisplayFootballName(value, kind = 'team') {
  let text = englishFootballName(value, kind);
  if (!text || !hanChar.test(text)) return text;
  text = text.replace(genericChinesePattern, from => genericChineseMap.get(from));
  const suffixes = kind === 'league'
    ? [['超', ' Premier League'], ['甲', ' Division 1'], ['乙', ' Division 2'],
       ['丙', ' Division 3'], ['杯', ' Cup'], ['盃', ' Cup'], ['联', ' League'], ['聯', ' League']]
    : [['联', ' United'], ['聯', ' United'], ['城', ' City'], ['镇', ' Town'],
       ['鎮', ' Town'], ['港', ' Port'], ['岛', ' Island'], ['島', ' Island'],
       ['队', ''], ['隊', '']];
  for (const [from, to] of suffixes) {
    if (text.length > from.length && text.trimEnd().endsWith(from)) {
      text = text.trimEnd().slice(0, -from.length) + to;
      break;
    }
  }
  let out = '';
  let token = '';
  const flush = () => {
    if (!token) return;
    if (out && /[A-Za-z0-9]$/.test(out)) out += ' ';
    out += token[0].toUpperCase() + token.slice(1);
    token = '';
  };
  for (const char of text) {
    if (hanChar.test(char)) token += chinesePinyin(char);
    else { flush(); out += char; }
  }
  flush();
  const result = out.replace(/\s+/g, ' ').trim();
  return result || text;
}

const nonLatinDisplay = /[^\p{Script=Latin}\p{N}\p{P}\p{Z}\p{S}\p{M}]/u;

function displayIdentity(value) {
  const original = String(value ?? '').trim();
  if (/^[A-Za-z0-9_-]{1,64}$/.test(original)) return original;
  let hash = 2166136261;
  for (let index = 0; index < original.length; index++) hash = Math.imul(hash ^ original.charCodeAt(index), 16777619);
  return (hash >>> 0).toString(16);
}

/** Strict display only. Unknown proper names remain in original_* metadata. */
export function englishSourceDisplayName(value, kind, fallback) {
  const normalized = englishFootballName(value, kind);
  return normalized && !nonLatinDisplay.test(normalized) ? normalized : fallback;
}

export function sourceFootballNames(row, strictEnglish = false) {
  const leagueId = displayIdentity(row?.subCateId ?? row?.leagueId ?? row?.competitionId ?? row?.subCateName ?? '');
  const originalHome = firstFootballName(row?.hostName, row?.homeName, row?.home_team,
    row?.homeTeamName, row?.hostTeamName, row?.team1Name,
    row?.hostTeam, row?.homeTeam, row?.host, row?.home, row?.teams?.home, row?.team1);
  const originalAway = firstFootballName(row?.guestName, row?.awayName, row?.away_team,
    row?.awayTeamName, row?.guestTeamName, row?.team2Name,
    row?.guestTeam, row?.awayTeam, row?.guest, row?.away, row?.teams?.away, row?.team2);
  const originalLeague = firstFootballName(row?.subCateName, row?.leagueName,
    row?.competitionName, row?.categoryName, row?.competition, row?.league);
  const sourceId = displayIdentity(row?.scheduleId ?? row?.schedule_id ?? row?.fixtureId ?? row?.id ??
    [originalHome, originalAway, originalLeague].join('|'));
  const home = [row?.hostNameEn, row?.hostNameEN, row?.hostName_en,
    row?.homeNameEn, row?.homeTeamNameEn, row?.hostTeamNameEn,
    row?.home_name_en, row?.team1NameEn,
    providerEnglishName(row?.hostTeam), providerEnglishName(row?.homeTeam),
    providerEnglishName(row?.host), providerEnglishName(row?.home),
    providerEnglishName(row?.teams?.home), providerEnglishName(row?.team1),
    originalHome];
  const away = [row?.guestNameEn, row?.guestNameEN, row?.guestName_en,
    row?.awayNameEn, row?.awayTeamNameEn, row?.guestTeamNameEn,
    row?.away_name_en, row?.team2NameEn,
    providerEnglishName(row?.guestTeam), providerEnglishName(row?.awayTeam),
    providerEnglishName(row?.guest), providerEnglishName(row?.away),
    providerEnglishName(row?.teams?.away), providerEnglishName(row?.team2),
    originalAway];
  const league = [row?.subCateNameEn, row?.subCateNameEN, row?.leagueNameEn, row?.leagueNameEN,
    row?.competitionNameEn, providerEnglishName(row?.competition), providerEnglishName(row?.league), originalLeague];
  const format = (values, kind, fallback) => {
    // A provider *_en field that still contains Chinese is not English:
    // skip it for a real alias/English value instead of pinyin-ing it.
    for (const value of values) {
      const display = englishSourceDisplayName(value, kind, '');
      if (display) return display;
    }
    // No curated alias: auto-translate the original Chinese name for
    // display (generic terms + pinyin) instead of showing Chinese or a
    // placeholder. Original identity stays in original_* metadata.
    const original = firstFootballName(values[values.length - 1]) ||
      firstFootballName(...values);
    return original ? (englishDisplayFootballName(original, kind) || original) : fallback;
  };
  const result = {
    home_team: format(home, 'team', 'Home team (' + sourceId + ')'),
    away_team: format(away, 'team', 'Away team (' + sourceId + ')'),
    league: format(league, 'league', 'Football league (' + leagueId + ')'),
  };
  if (!strictEnglish) return result;
  // Canonical fields already contain the display names. Do not duplicate them
  // into *_en or duplicate unchanged originals: 4,000-row catalogs have a 2MiB
  // relay body limit. Raw teams are retained only when needed for identity.
  if (originalHome && originalHome !== result.home_team) result.original_home_team = originalHome;
  if (originalAway && originalAway !== result.away_team) result.original_away_team = originalAway;
  return result;
}

/** Streamer proper nicknames are identities, not team-name translations. */
export function englishStreamerName(anchor, index, prefix = 'Streamer') {
  const original = firstFootballName(anchor?.nickName, anchor?.nick_name, anchor?.name);
  const provided = firstFootballName(anchor?.nickNameEn, anchor?.nick_name_en, anchor?.nameEn, providerEnglishName(anchor));
  const label = provided && !nonLatinDisplay.test(provided)
    ? provided : original && !nonLatinDisplay.test(original) ? latinText(original) : prefix + ' ' + (index + 1);
  const language = /[粤粵][语語]|cantonese/i.test(original) ? 'Cantonese'
    : /[国國][语語]|普通[话話]|mandarin/i.test(original) ? 'Mandarin' : null;
  return {
    nick_name: language && !new RegExp(language, 'i').test(label) ? label + ' (' + language + ')' : label,
    original_nick_name: original || null, import_name: original || prefix + ' ' + (index + 1),
    commentary_language: language,
  };
}
