#!/usr/bin/env python3
"""Generate sql/06_seed.sql: one year (2026) of realistic data for schema food.

Usage:  python3 seed/generate_seed.py          (writes sql/06_seed.sql)

Standard library only. The random generator has a fixed seed, so the output is
the same on every run.

How it works
  The year is simulated as a stream of timed events (orders being placed,
  prepared, dispatched and delivered; deliveries from suppliers; prep batches;
  waste; stock counts). Events are processed in time order, and stock, wallet
  balances and courier loads are tracked while they happen. An order is only
  placed when its ingredients are available, a courier only carries 3 orders,
  a wallet never goes below zero. The result is written as plain INSERTs; the
  stock trigger then rebuilds current stock from the movements, and a check
  block at the end of the seed verifies every ledger against its balance.
"""
import datetime as dt
import heapq
import itertools
import math
import random
from decimal import Decimal as D, ROUND_HALF_UP, ROUND_DOWN
from pathlib import Path

R = random.Random(351)
TZ = dt.timezone(dt.timedelta(hours=3))
YEAR_START = dt.datetime(2026, 1, 1, tzinfo=TZ)
T_END = dt.datetime(2026, 12, 31, 22, 30, tzinfo=TZ)   # the moment the data is taken
PRICE_CHANGE = dt.datetime(2026, 7, 1, tzinfo=TZ)
FEE_CHANGE = dt.datetime(2026, 9, 1, tzinfo=TZ)
KZS_RETIRED = dt.datetime(2026, 9, 15, tzinfo=TZ)
PROMISE = dt.timedelta(minutes=45)
OUT = Path(__file__).resolve().parent.parent / "sql" / "06_seed.sql"


def q2(x):
    return D(x).quantize(D("0.01"), ROUND_HALF_UP)


def q3(x):
    return D(x).quantize(D("0.001"), ROUND_HALF_UP)


def at(day, hh, mm=0):
    return dt.datetime(day.year, day.month, day.day, hh, mm, tzinfo=TZ)


def minutes(a, b=None):
    return dt.timedelta(minutes=R.randint(a, b) if b is not None else a)


# ---------------------------------------------------------------------------
# Static data
# ---------------------------------------------------------------------------
# code, name, city, district, address, phone, orders per day
BRANCHES = [
    ("KDK", "Lezzet Durağı Kadıköy", "Istanbul", "Kadıköy", "Caferağa Mah. Moda Cad. No:42", "0216 345 12 40", 4.0),
    ("BJK", "Lezzet Durağı Beşiktaş", "Istanbul", "Beşiktaş", "Sinanpaşa Mah. Ihlamurdere Cad. No:18", "0212 259 33 18", 3.6),
    ("CNK", "Lezzet Durağı Çankaya", "Ankara", "Çankaya", "Kızılay Mah. Tunalı Hilmi Cad. No:77", "0312 418 25 70", 2.8),
    ("ALS", "Lezzet Durağı Alsancak", "Izmir", "Konak", "Alsancak Mah. Kıbrıs Şehitleri Cad. No:55", "0232 464 18 55", 2.7),
]
# branch -> district -> (fee until FEE_CHANGE, fee after)
ZONES = {
    "KDK": {"Moda": (25, 30), "Kadıköy Merkez": (20, 20), "Fenerbahçe": (30, 30),
            "Göztepe": (35, 35), "Üsküdar": (40, 40), "Ataşehir": (45, 50)},
    "BJK": {"Beşiktaş Merkez": (20, 20), "Ortaköy": (25, 25), "Levent": (30, 30),
            "Etiler": (30, 35), "Şişli": (40, 40), "Nişantaşı": (35, 35)},
    "CNK": {"Kızılay": (20, 20), "Bahçelievler": (25, 25), "Ayrancı": (25, 25),
            "Çukurambar": (30, 30), "Ümitköy": (45, 50), "Çayyolu": (45, 45)},
    "ALS": {"Alsancak": (20, 20), "Konak": (25, 25), "Hatay": (30, 30),
            "Buca": (35, 35), "Bornova": (40, 40), "Karşıyaka": (40, 45)},
}
BRANCH_CITY = {b[0]: b[2] for b in BRANCHES}

# code, name, unit, purchase price per unit (TRY)
RAW = [
    ("FLOUR", "Wheat flour", "kg", 22), ("YEAST", "Dry yeast", "kg", 160), ("SALT", "Salt", "kg", 12),
    ("SUGAR", "Granulated sugar", "kg", 38), ("BEEF-MINCE", "Minced beef", "kg", 650),
    ("LAMB-MINCE", "Minced lamb", "kg", 720), ("LAMB-CUBE", "Lamb cubes", "kg", 780),
    ("BEEF-CUBE", "Beef cubes", "kg", 700), ("CHICKEN-THIGH", "Chicken thigh", "kg", 210),
    ("CHICKEN-BREAST", "Chicken breast", "kg", 230), ("TAIL-FAT", "Lamb tail fat", "kg", 300),
    ("ONION", "Onion", "kg", 18), ("TOMATO", "Tomato", "kg", 35), ("GREEN-PEPPER", "Green pepper", "kg", 45),
    ("RED-PEPPER", "Red bell pepper", "kg", 55), ("GARLIC", "Garlic", "kg", 120), ("PARSLEY", "Parsley", "kg", 60),
    ("LEMON", "Lemon", "kg", 40), ("LETTUCE", "Lettuce", "pcs", 20), ("CUCUMBER", "Cucumber", "kg", 30),
    ("EGGPLANT", "Eggplant", "kg", 40), ("POTATO", "Potato", "kg", 20), ("CARROT", "Carrot", "kg", 20),
    ("RED-LENTIL", "Red lentils", "kg", 70), ("BULGUR", "Bulgur", "kg", 45), ("RICE", "Baldo rice", "kg", 75),
    ("VERMICELLI", "Vermicelli", "kg", 55), ("CHICKPEA", "Chickpeas", "kg", 80), ("BUTTER", "Butter", "kg", 420),
    ("OLIVE-OIL", "Olive oil", "l", 380), ("SUNFLOWER-OIL", "Sunflower oil", "l", 95),
    ("PEPPER-PASTE", "Red pepper paste", "kg", 140), ("TOMATO-PASTE", "Tomato paste", "kg", 90),
    ("BLACK-PEPPER", "Black pepper", "kg", 450), ("CHILI-FLAKES", "Chili flakes", "kg", 380),
    ("CUMIN", "Cumin", "kg", 500), ("SUMAC", "Sumac", "kg", 350), ("DRIED-MINT", "Dried mint", "kg", 300),
    ("YOGHURT", "Yoghurt", "kg", 70), ("MILK", "Milk", "l", 35), ("EGG", "Egg", "pcs", 5),
    ("KASAR", "Kaşar cheese", "kg", 380), ("WHITE-CHEESE", "White cheese", "kg", 300),
    ("KUNEFE-CHEESE", "Unsalted künefe cheese", "kg", 330), ("KADAYIF", "Kadayıf pastry", "kg", 160),
    ("PISTACHIO", "Ground pistachio", "kg", 1500), ("WALNUT", "Walnut", "kg", 600),
    ("SEMOLINA", "Semolina", "kg", 40), ("STARCH", "Corn starch", "kg", 60), ("LAVASH", "Lavash bread", "pcs", 6),
    ("PICKLES", "Pickles", "kg", 70), ("AYRAN", "Ayran 300 ml", "pcs", 12), ("COLA", "Cola 330 ml", "pcs", 22),
    ("SALGAM", "Şalgam 330 ml", "pcs", 18), ("WATER", "Water 500 ml", "pcs", 5),
    ("MINERAL", "Mineral water 200 ml", "pcs", 10),
]
# prepared code -> (name, unit, batch yield, [(component, quantity per batch)])
PREP = {
    "KOFTE-MIX": ("Köfte mix", "kg", 5, [("BEEF-MINCE", 4), ("ONION", "0.6"), ("EGG", 6), ("PARSLEY", "0.1"),
                                           ("SALT", "0.05"), ("CUMIN", "0.03"), ("BLACK-PEPPER", "0.02")]),
    "ADANA-MIX": ("Adana kebab mix", "kg", 5, [("LAMB-MINCE", "4.2"), ("TAIL-FAT", "0.6"), ("CHILI-FLAKES", "0.08"),
                                                ("RED-PEPPER", "0.3"), ("SALT", "0.06")]),
    "PIDE-DOUGH": ("Pide dough", "kg", 10, [("FLOUR", 6), ("YEAST", "0.08"), ("SALT", "0.1"), ("SUGAR", "0.05"),
                                             ("SUNFLOWER-OIL", "0.2")]),
    "TOMATO-SAUCE": ("Tomato sauce", "kg", 5, [("TOMATO", 4), ("TOMATO-PASTE", "0.4"), ("OLIVE-OIL", "0.2"),
                                               ("GARLIC", "0.1"), ("SALT", "0.05")]),
    "LAHMACUN-MIX": ("Lahmacun topping", "kg", 5, [("BEEF-MINCE", "2.5"), ("ONION", "0.8"), ("TOMATO", 1),
                                                    ("GREEN-PEPPER", "0.4"), ("PEPPER-PASTE", "0.2"),
                                                    ("PARSLEY", "0.1"), ("CHILI-FLAKES", "0.03"), ("SALT", "0.04")]),
    "SYRUP": ("Dessert syrup", "l", 4, [("SUGAR", "2.5"), ("LEMON", "0.2")]),
    "CHICKEN-MARINADE": ("Marinated chicken", "kg", 5, [("CHICKEN-THIGH", "4.5"), ("YOGHURT", "0.4"),
                                                         ("PEPPER-PASTE", "0.15"), ("GARLIC", "0.05"),
                                                         ("OLIVE-OIL", "0.1")]),
}
PREP_PRICE = {"PIDE-DOUGH": 30, "SYRUP": 55}   # prepared ingredients that can also be bought

CATEGORIES = ["Soups", "Grills", "Pide and Lahmacun", "Home Cooking", "Desserts", "Beverages"]
# code, name, category, price H1, popularity, [(ingredient, quantity per portion)]
MENU = [
    ("MRC", "Mercimek Çorbası", "Soups", 120, 6, [("RED-LENTIL", "0.06"), ("ONION", "0.02"), ("CARROT", "0.02"), ("BUTTER", "0.01"), ("PEPPER-PASTE", "0.005"), ("SALT", "0.002"), ("LEMON", "0.02")]),
    ("EZO", "Ezogelin Çorbası", "Soups", 125, 4, [("RED-LENTIL", "0.05"), ("BULGUR", "0.015"), ("RICE", "0.01"), ("TOMATO-PASTE", "0.01"), ("DRIED-MINT", "0.002"), ("BUTTER", "0.01"), ("ONION", "0.02")]),
    ("YAY", "Yayla Çorbası", "Soups", 125, 3, [("YOGHURT", "0.12"), ("RICE", "0.02"), ("EGG", "0.5"), ("FLOUR", "0.01"), ("DRIED-MINT", "0.002"), ("BUTTER", "0.01")]),
    ("TVS", "Tavuk Suyu Çorbası", "Soups", 130, 3, [("CHICKEN-BREAST", "0.06"), ("VERMICELLI", "0.03"), ("CARROT", "0.02"), ("LEMON", "0.02"), ("BUTTER", "0.01")]),
    ("ADN", "Adana Kebap", "Grills", 420, 10, [("ADANA-MIX", "0.2"), ("LAVASH", 1), ("TOMATO", "0.08"), ("GREEN-PEPPER", "0.05"), ("ONION", "0.05"), ("SUMAC", "0.002"), ("PARSLEY", "0.01")]),
    ("URF", "Urfa Kebap", "Grills", 410, 5, [("ADANA-MIX", "0.2"), ("LAVASH", 1), ("TOMATO", "0.08"), ("ONION", "0.05"), ("PARSLEY", "0.01")]),
    ("KFT", "Izgara Köfte", "Grills", 360, 9, [("KOFTE-MIX", "0.2"), ("RICE", "0.08"), ("TOMATO", "0.06"), ("GREEN-PEPPER", "0.04"), ("PICKLES", "0.03")]),
    ("TVK", "Tavuk Şiş", "Grills", 330, 8, [("CHICKEN-MARINADE", "0.22"), ("LAVASH", 1), ("TOMATO", "0.06"), ("GREEN-PEPPER", "0.04"), ("BULGUR", "0.06")]),
    ("KZS", "Kuzu Şiş", "Grills", 520, 3, [("LAMB-CUBE", "0.22"), ("LAVASH", 1), ("TOMATO", "0.06"), ("ONION", "0.05"), ("OLIVE-OIL", "0.01")]),
    ("KRS", "Karışık Izgara", "Grills", 640, 4, [("ADANA-MIX", "0.12"), ("KOFTE-MIX", "0.12"), ("CHICKEN-MARINADE", "0.12"), ("LAVASH", 1), ("TOMATO", "0.1"), ("GREEN-PEPPER", "0.06")]),
    ("BYT", "Beyti Kebap", "Grills", 450, 4, [("ADANA-MIX", "0.2"), ("LAVASH", 1), ("YOGHURT", "0.1"), ("TOMATO-SAUCE", "0.06"), ("BUTTER", "0.015")]),
    ("LHM", "Lahmacun", "Pide and Lahmacun", 75, 12, [("LAHMACUN-MIX", "0.1"), ("PIDE-DOUGH", "0.12"), ("LEMON", "0.02"), ("PARSLEY", "0.01"), ("LETTUCE", "0.1")]),
    ("KYM", "Kıymalı Pide", "Pide and Lahmacun", 260, 6, [("PIDE-DOUGH", "0.25"), ("BEEF-MINCE", "0.12"), ("ONION", "0.03"), ("TOMATO", "0.04"), ("GREEN-PEPPER", "0.02"), ("BUTTER", "0.01")]),
    ("KSR", "Kaşarlı Pide", "Pide and Lahmacun", 240, 5, [("PIDE-DOUGH", "0.25"), ("KASAR", "0.15"), ("BUTTER", "0.015"), ("EGG", 1)]),
    ("KSB", "Kuşbaşılı Pide", "Pide and Lahmacun", 320, 4, [("PIDE-DOUGH", "0.25"), ("BEEF-CUBE", "0.15"), ("TOMATO", "0.04"), ("GREEN-PEPPER", "0.03"), ("BUTTER", "0.01")]),
    ("KRP", "Karışık Pide", "Pide and Lahmacun", 330, 4, [("PIDE-DOUGH", "0.25"), ("BEEF-MINCE", "0.08"), ("KASAR", "0.1"), ("EGG", 1), ("BUTTER", "0.01")]),
    ("PYP", "Peynirli Pide", "Pide and Lahmacun", 230, 3, [("PIDE-DOUGH", "0.25"), ("WHITE-CHEESE", "0.15"), ("EGG", 1), ("PARSLEY", "0.01")]),
    ("KRN", "Karnıyarık", "Home Cooking", 280, 4, [("EGGPLANT", "0.35"), ("BEEF-MINCE", "0.08"), ("ONION", "0.05"), ("TOMATO", "0.08"), ("GREEN-PEPPER", "0.04"), ("SUNFLOWER-OIL", "0.05")]),
    ("IMB", "İmam Bayıldı", "Home Cooking", 240, 2, [("EGGPLANT", "0.35"), ("ONION", "0.1"), ("TOMATO", "0.1"), ("GARLIC", "0.01"), ("OLIVE-OIL", "0.05")]),
    ("PLV", "Tereyağlı Pilav", "Home Cooking", 110, 6, [("RICE", "0.12"), ("BUTTER", "0.015"), ("VERMICELLI", "0.02"), ("SALT", "0.002")]),
    ("NHT", "Etli Nohut", "Home Cooking", 180, 3, [("CHICKPEA", "0.12"), ("ONION", "0.03"), ("TOMATO-PASTE", "0.015"), ("BUTTER", "0.01"), ("BEEF-CUBE", "0.03")]),
    ("TAS", "Tas Kebabı", "Home Cooking", 340, 3, [("BEEF-CUBE", "0.18"), ("POTATO", "0.1"), ("ONION", "0.05"), ("TOMATO-PASTE", "0.015"), ("BUTTER", "0.015")]),
    ("CBN", "Çoban Salata", "Home Cooking", 110, 5, [("TOMATO", "0.15"), ("CUCUMBER", "0.1"), ("GREEN-PEPPER", "0.04"), ("ONION", "0.03"), ("PARSLEY", "0.01"), ("LEMON", "0.02"), ("OLIVE-OIL", "0.015")]),
    ("KNF", "Künefe", "Desserts", 220, 6, [("KADAYIF", "0.1"), ("KUNEFE-CHEESE", "0.1"), ("BUTTER", "0.03"), ("SYRUP", "0.08"), ("PISTACHIO", "0.01")]),
    ("STL", "Fırın Sütlaç", "Desserts", 140, 4, [("MILK", "0.3"), ("RICE", "0.03"), ("SUGAR", "0.05"), ("STARCH", "0.01")]),
    ("RVN", "Revani", "Desserts", 130, 2, [("SEMOLINA", "0.05"), ("FLOUR", "0.03"), ("EGG", 1), ("SUGAR", "0.03"), ("SYRUP", "0.07")]),
    ("KZD", "Kazandibi", "Desserts", 145, 2, [("MILK", "0.28"), ("SUGAR", "0.05"), ("STARCH", "0.02"), ("BUTTER", "0.01")]),
    ("AYR", "Ayran", "Beverages", 40, 11, [("AYRAN", 1)]),
    ("KOL", "Kola", "Beverages", 60, 7, [("COLA", 1)]),
    ("SLG", "Şalgam", "Beverages", 50, 5, [("SALGAM", 1)]),
    ("SU", "Su", "Beverages", 20, 5, [("WATER", 1)]),
    ("MDN", "Maden Suyu", "Beverages", 35, 4, [("MINERAL", 1)]),
]
BEVERAGES = {m[0] for m in MENU if m[2] == "Beverages"}

# name, city, lead time days, ingredients offered
SUPPLIERS = [
    ("Anadolu Un ve Tahıl A.Ş.", "Konya", 4, ["FLOUR", "SEMOLINA", "BULGUR", "RICE", "RED-LENTIL", "CHICKPEA", "VERMICELLI", "STARCH", "YEAST"]),
    ("Trakya Et Entegre", "Tekirdağ", 2, ["BEEF-MINCE", "LAMB-MINCE", "LAMB-CUBE", "BEEF-CUBE", "TAIL-FAT", "CHICKEN-THIGH", "CHICKEN-BREAST"]),
    ("Ege Tavukçuluk", "Manisa", 2, ["CHICKEN-THIGH", "CHICKEN-BREAST", "EGG"]),
    ("Bereket Hal Sebze Meyve", "Istanbul", 1, ["ONION", "TOMATO", "GREEN-PEPPER", "RED-PEPPER", "GARLIC", "PARSLEY", "LEMON", "LETTUCE", "CUCUMBER", "EGGPLANT", "POTATO", "CARROT"]),
    ("Başkent Hal Gıda", "Ankara", 1, ["ONION", "TOMATO", "GREEN-PEPPER", "RED-PEPPER", "GARLIC", "PARSLEY", "LEMON", "LETTUCE", "CUCUMBER", "EGGPLANT", "POTATO", "CARROT"]),
    ("Kordon Hal Sebzecilik", "Izmir", 1, ["ONION", "TOMATO", "GREEN-PEPPER", "RED-PEPPER", "GARLIC", "PARSLEY", "LEMON", "LETTUCE", "CUCUMBER", "EGGPLANT", "POTATO", "CARROT"]),
    ("Yayla Süt Ürünleri", "Bursa", 2, ["YOGHURT", "MILK", "BUTTER", "KASAR", "WHITE-CHEESE", "KUNEFE-CHEESE", "AYRAN"]),
    ("Baharat Dünyası", "Gaziantep", 5, ["BLACK-PEPPER", "CHILI-FLAKES", "CUMIN", "SUMAC", "DRIED-MINT", "PEPPER-PASTE", "TOMATO-PASTE", "SALT", "PISTACHIO", "WALNUT"]),
    ("Akdeniz Yağ Sanayi", "Aydın", 3, ["OLIVE-OIL", "SUNFLOWER-OIL", "PICKLES"]),
    ("Antep Tatlıcılık Malzemeleri", "Gaziantep", 4, ["KADAYIF", "SYRUP", "PISTACHIO", "SUGAR", "KUNEFE-CHEESE", "WALNUT", "SEMOLINA", "STARCH"]),
    ("Marmara İçecek Dağıtım", "Istanbul", 3, ["AYRAN", "COLA", "SALGAM", "WATER", "MINERAL"]),
    ("Toptan Gıda Pazarı", "Ankara", 2, ["FLOUR", "SUGAR", "SALT", "RICE", "SUNFLOWER-OIL", "TOMATO-PASTE", "PEPPER-PASTE", "LAVASH", "PIDE-DOUGH", "COLA", "WATER", "MINERAL", "VERMICELLI", "CHICKPEA", "RED-LENTIL", "PICKLES", "YEAST", "STARCH", "YOGHURT", "MILK", "BUTTER", "EGG", "KASAR", "WHITE-CHEESE", "AYRAN", "SALGAM", "OLIVE-OIL", "BLACK-PEPPER", "CUMIN", "SUMAC", "DRIED-MINT", "CHILI-FLAKES", "BULGUR", "SEMOLINA"]),
]
CITY_PRODUCE = {"Istanbul": "Bereket Hal Sebze Meyve", "Ankara": "Başkent Hal Gıda", "Izmir": "Kordon Hal Sebzecilik"}

# code, kind, %, min subtotal, from, to, max uses, chance to be used
CAMPAIGNS = [
    ("KIS10", "PERCENT", 10, 400, (1, 5), (2, 28), 150, 0.15),
    ("SEVGILI15", "PERCENT", 15, 500, (2, 10), (2, 16), 12, 0.80),
    ("BAHAR10", "PERCENT", 10, 400, (4, 1), (5, 31), 300, 0.12),
    ("YAZKARGO", "FREE_DELIVERY", None, 300, (7, 1), (8, 31), 300, 0.20),
    ("OKUL15", "PERCENT", 15, 500, (9, 8), (10, 5), 90, 0.25),
    ("YILSONU20", "PERCENT", 20, 600, (12, 1), (12, 31), 60, 0.35),
]

FIRST_F = ["Ayşe", "Zeynep", "Elif", "Fatma", "Merve", "Esra", "Büşra", "Selin", "Deniz", "Ceren", "Ece", "Gizem",
           "İrem", "Melike", "Nisa", "Sena", "Yasemin", "Derya", "Hande", "Pınar", "Burcu", "Tuğba", "Ebru", "Gamze"]
FIRST_M = ["Mehmet", "Mustafa", "Ahmet", "Ali", "Hüseyin", "Hasan", "İbrahim", "Emre", "Burak", "Can", "Murat",
           "Oğuz", "Serkan", "Kerem", "Onur", "Tolga", "Barış", "Cem", "Volkan", "Yusuf", "Eren", "Kaan", "Umut", "Alper"]
LAST = ["Yılmaz", "Kaya", "Demir", "Şahin", "Çelik", "Yıldız", "Yıldırım", "Öztürk", "Aydın", "Özdemir", "Arslan",
        "Doğan", "Kılıç", "Aslan", "Çetin", "Kara", "Koç", "Kurt", "Özkan", "Şimşek", "Polat", "Korkmaz", "Erdoğan",
        "Güneş", "Aktaş", "Tekin", "Bulut", "Karaca", "Uçar", "Akın", "Ünal", "Taş", "Bozkurt", "Sarı", "Avcı"]
OTHER_CITIES = {"Bursa": ["Nilüfer", "Osmangazi"], "Antalya": ["Muratpaşa", "Konyaaltı"],
                "Eskişehir": ["Tepebaşı", "Odunpazarı"], "Konya": ["Selçuklu", "Meram"],
                "Trabzon": ["Ortahisar"], "Kocaeli": ["İzmit"]}
STREETS = ["Bağdat Cad.", "Atatürk Cad.", "Cumhuriyet Cad.", "İnönü Cad.", "Gazi Bulvarı", "Lale Sok.",
           "Menekşe Sok.", "Çınar Sok.", "Ihlamur Sok.", "Kavak Sok.", "Akasya Sok.", "Papatya Sok.",
           "Zambak Sok.", "Gül Sok.", "Selvi Sok.", "Manolya Sok."]
ASCII = str.maketrans("çğıöşüÇĞİÖŞÜ", "cgiosuCGIOSU")

# ---------------------------------------------------------------------------
# Rows to emit, keyed by table
# ---------------------------------------------------------------------------
rows = {t: [] for t in [
    "branch", "delivery_zone", "employee", "courier", "cook", "courier_shift", "customer", "customer_address",
    "category", "menu_item", "ingredient", "recipe_line", "prep_recipe_line", "supplier", "supplier_offer",
    "branch_stock", "purchase_order", "po_line", "prep_batch", "campaign", "customer_order", "order_line",
    "payment", "refund", "wallet_transaction", "review", "stock_movement"]}
used_phones = set()


def phone(prefix=None):
    while True:
        p = prefix or R.choice(["0532", "0533", "0535", "0536", "0542", "0543", "0505", "0506", "0552", "0555"])
        s = f"{p} {R.randint(200, 999)} {R.randint(10, 99)} {R.randint(10, 99)}"
        if s not in used_phones:
            used_phones.add(s)
            return s


def person():
    return f"{R.choice(FIRST_F + FIRST_M)} {R.choice(LAST)}"


# Branches and zones -------------------------------------------------------
branch_id = {}
for i, (code, name, city, district, address, ph, _) in enumerate(BRANCHES, 1):
    branch_id[code] = i
    rows["branch"].append((i, code, name, city, district, address, ph))
    for dist, (_, fee_now) in ZONES[code].items():
        rows["delivery_zone"].append((i, dist, q2(fee_now)))


def zone_fee(b, district, t):
    before, after = ZONES[b][district]
    return q2(after if t >= FEE_CHANGE else before)


# Employees: per branch 1 manager, 3 cooks, 4 couriers, 2 cashiers ----------
emp_seq = itertools.count(1)
couriers = {}            # branch -> [employee_id]
plate_city = {"Istanbul": "34", "Ankara": "06", "Izmir": "35"}
for b, *_ in BRANCHES:
    bid = branch_id[b]
    mgr = next(emp_seq)
    rows["employee"].append((mgr, bid, None, "MANAGER", person(), phone(), dt.date(R.randint(2018, 2022), R.randint(1, 12), R.randint(1, 28)), q2(R.randint(62, 75) * 1000)))
    for station in ["GRILL", "PIDE_OVEN", "SOUP"] + (["DESSERT"] if b in ("KDK", "BJK") else []):
        e = next(emp_seq)
        rows["employee"].append((e, bid, mgr, "COOK", person(), phone(), dt.date(R.randint(2019, 2025), R.randint(1, 12), R.randint(1, 28)), q2(R.randint(38, 48) * 1000)))
        rows["cook"].append((e, station))
    couriers[b] = []
    for k in range(4):
        e = next(emp_seq)
        rows["employee"].append((e, bid, mgr, "COURIER", person(), phone(), dt.date(R.randint(2021, 2025), R.randint(1, 12), R.randint(1, 28)), q2(R.randint(33, 38) * 1000)))
        vehicle = "BICYCLE" if (b == "BJK" and k == 3) else ("SCOOTER" if k == 2 else "MOTORBIKE")
        plate = None if vehicle == "BICYCLE" else f"{plate_city[BRANCH_CITY[b]]} {''.join(R.choice('ABCDEFGHJKLMNPRSTUVYZ') for _ in range(R.choice([2, 3])))} {R.randint(100, 9999)}"
        rows["courier"].append((e, vehicle, plate))
        couriers[b].append(e)
    for _ in range(2):
        e = next(emp_seq)
        rows["employee"].append((e, bid, mgr, "CASHIER", person(), phone(), dt.date(R.randint(2022, 2025), R.randint(1, 12), R.randint(1, 28)), q2(R.randint(32, 35) * 1000)))

# Courier shifts: lunch 11:00-15:30 and dinner 17:30-23:59, two couriers each
shift_seq = itertools.count(1)
shifts = {}              # (branch, date, 'L'/'D') -> [courier ids]
day = YEAR_START.date()
d_index = 0
while day <= T_END.date():
    for b in couriers:
        c = couriers[b]
        for part, (h1, m1, h2, m2), who in (("L", (11, 0, 15, 30), [c[d_index % 4], c[(d_index + 1) % 4]]),
                                            ("D", (17, 30, 23, 59), [c[(d_index + 2) % 4], c[(d_index + 3) % 4]])):
            for cid in who:
                rows["courier_shift"].append((next(shift_seq), cid, at(day, h1, m1), at(day, h2, m2)))
            shifts[(b, day, part)] = who
    day += dt.timedelta(days=1)
    d_index += 1

# Ingredients, menu, recipes -------------------------------------------------
ing_id, ing_unit, ing_price = {}, {}, {}
for i, (code, name, unit, price) in enumerate(RAW, 1):
    ing_id[code], ing_unit[code], ing_price[code] = i, unit, D(price)
    rows["ingredient"].append((i, code, name, unit, None))
for code, (name, unit, yld, comps) in PREP.items():
    i = len(ing_id) + 1
    ing_id[code], ing_unit[code] = i, unit
    ing_price[code] = D(PREP_PRICE.get(code, 0))
    rows["ingredient"].append((i, code, name, unit, q3(yld)))
    for comp, qty in comps:
        rows["prep_recipe_line"].append((i, ing_id[comp], q3(qty)))
PREP_YIELD = {c: D(v[2]) for c, v in PREP.items()}
PREP_COMPS = {c: [(comp, D(str(q))) for comp, q in v[3]] for c, v in PREP.items()}

cat_id = {c: i for i, c in enumerate(CATEGORIES, 1)}
rows["category"] = [(i, c) for c, i in cat_id.items()]
menu_id, menu_recipe, menu_pop = {}, {}, {}
price_h1, price_h2 = {}, {}
for i, (code, name, cat, p1, pop, recipe) in enumerate(MENU, 1):
    menu_id[code] = i
    menu_recipe[code] = [(ing, D(str(q))) for ing, q in recipe]
    menu_pop[code] = pop
    price_h1[code] = q2(p1)
    # Prices rise on 1 July by 10-15 %, rounded to 5 TRY; beverages by 5 TRY.
    p2 = p1 + 5 if cat == "Beverages" else int(math.ceil(p1 * R.uniform(1.10, 1.15) / 5) * 5)
    price_h2[code] = q2(p2)
    rows["menu_item"].append((i, code, name, cat_id[cat], price_h2[code], code != "KZS"))
    for ing, q in menu_recipe[code]:
        rows["recipe_line"].append((i, ing_id[ing], q3(q)))


def menu_price(code, t):
    return price_h1[code] if t < PRICE_CHANGE else price_h2[code]


def item_active(code, t):
    return not (code == "KZS" and t >= KZS_RETIRED)


# Suppliers and offers -------------------------------------------------------
sup_id, offers = {}, {}          # offers[ingredient] -> [(supplier, price, lead)]
for i, (name, city, lead, items) in enumerate(SUPPLIERS, 1):
    sup_id[name] = i
    rows["supplier"].append((i, name, city, phone("0" + R.choice(["212", "312", "232", "224", "332", "342", "282", "256"])),
                             "satis@" + name.split()[0].lower().translate(ASCII) + "-" + city.lower().translate(ASCII) + ".com.tr"))
    for ing in items:
        price = q2(ing_price[ing] * D(str(round(R.uniform(0.88, 1.15), 3))))
        offers.setdefault(ing, []).append((name, price, lead))
preferred = {}
for ing, offs in offers.items():
    # Mostly the cheapest offer is preferred, but not always (reliability, lead time).
    pick = min(offs, key=lambda o: o[1]) if R.random() < 0.6 else R.choice(offs)
    preferred[ing] = pick[0]
    for name, price, lead in offs:
        rows["supplier_offer"].append((sup_id[name], ing_id[ing], price, lead, name == pick[0]))

# Campaigns ------------------------------------------------------------------
camp = []
for i, (code, kind, pct, min_sub, f, t, max_uses, chance) in enumerate(CAMPAIGNS, 1):
    vf = dt.datetime(2026, f[0], f[1], tzinfo=TZ)
    vt = dt.datetime(2026, t[0], t[1], 23, 59, 59, tzinfo=TZ)
    camp.append({"id": i, "code": code, "kind": kind, "pct": pct, "min": q2(min_sub), "from": vf, "to": vt,
                 "max": max_uses, "chance": chance, "uses": 0})
    rows["campaign"].append((i, code, kind, None if pct is None else q2(pct), q2(min_sub), vf, vt, max_uses))

# Customers and addresses ----------------------------------------------------
cust = []                         # dicts
cust_seq = itertools.count(1)
used_emails = set()


def new_customer(city, districts, joined, active=True):
    cid = next(cust_seq)
    first = R.choice(FIRST_F + FIRST_M)
    last = R.choice(LAST)
    base = f"{first}.{last}".lower().translate(ASCII)
    email = f"{base}@{R.choice(['gmail.com', 'hotmail.com', 'outlook.com', 'yandex.com', 'icloud.com'])}"
    n = 2
    while email.split("@")[0] in used_emails:
        email = f"{base}{n}@{email.split('@')[1]}"
        n += 1
    used_emails.add(email.split("@")[0])
    c = {"id": cid, "name": f"{first} {last}", "city": city, "addresses": [], "joined": joined,
         "active": active, "weight": R.lognormvariate(0, 0.8), "wallet_user": R.random() < 0.45,
         "balance": D("0.00")}
    labels = ["Home", "Work"]
    for no, dist in enumerate(districts, 1):
        c["addresses"].append((no, dist))
        rows["customer_address"].append((cid, no, labels[no - 1], city, dist,
                                         f"{R.choice(STREETS)} No:{R.randint(1, 140)} D:{R.randint(1, 24)}"))
    rows["customer"].append((cid, c["name"], phone(), email, joined))
    cust.append(c)
    return c


def join_date():
    if R.random() < 0.7:     # existing customers
        return dt.datetime(2025, R.randint(1, 12), R.randint(1, 28), R.randint(9, 22), R.randint(0, 59), tzinfo=TZ)
    return dt.datetime(2026, R.randint(1, 11), R.randint(1, 28), R.randint(9, 22), R.randint(0, 59), tzinfo=TZ)


city_branches = {}
for b, *_rest in BRANCHES:
    city_branches.setdefault(BRANCH_CITY[b], []).append(b)
plan = {"Istanbul": 62, "Ankara": 30, "Izmir": 28}
for city, n in plan.items():
    districts = [d for b in city_branches[city] for d in ZONES[b]]
    for k in range(n):
        ds = R.sample(districts, 2 if R.random() < 0.45 else 1)
        new_customer(city, ds, join_date(), active=(k % 13 != 5))   # a few never order
for city, dists in OTHER_CITIES.items():
    for _ in range(3):
        new_customer(city, R.sample(dists, 1 if len(dists) == 1 or R.random() < 0.6 else 2), join_date(), active=False)

district_branch = {(BRANCH_CITY[b], d): b for b in ZONES for d in ZONES[b]}

# ---------------------------------------------------------------------------
# Daily usage estimates (for reorder levels and purchasing)
# ---------------------------------------------------------------------------
MONTH_F = {1: 1.0, 2: 0.95, 3: 1.0, 4: 1.0, 5: 1.05, 6: 0.95, 7: 0.85, 8: 0.8, 9: 1.0, 10: 1.05, 11: 1.1, 12: 1.2}
WEEKDAY_F = {0: 0.9, 1: 0.9, 2: 0.95, 3: 1.0, 4: 1.3, 5: 1.5, 6: 1.4}
LINES_DIST = [(1, 0.25), (2, 0.35), (3, 0.25), (4, 0.15)]
BRANCH_RATE = {b[0]: b[6] for b in BRANCHES}


def expected_usage(b, when):
    """Expected usage per day of every ingredient at branch b, in its unit."""
    active = [m for m in menu_pop if item_active(m, when)]
    tot = sum(menu_pop[m] for m in active)
    orders = D(str(BRANCH_RATE[b] * 1.1))
    use = {i: D(0) for i in ing_id}
    for m in active:
        portions = orders * D("2.3") * D(menu_pop[m]) / D(tot) * (D("1.8") if m in BEVERAGES else D("1.3"))
        for ing, q in menu_recipe[m]:
            use[ing] += portions * q
    for p in PREP:                          # expand prepared ingredients into components
        for comp, q in PREP_COMPS[p]:
            use[comp] += use[p] / PREP_YIELD[p] * q
    return use


USAGE_H1 = {b: expected_usage(b, YEAR_START) for b in BRANCH_RATE}
USAGE_H2 = {b: expected_usage(b, KZS_RETIRED) for b in BRANCH_RATE}


def usage(b, ing, t):
    return (USAGE_H2 if t >= KZS_RETIRED else USAGE_H1)[b][ing]


# Minimum stock of a component: enough for 1.5 batches of each prepared ingredient using it.
BATCH_FLOOR = {}
for _p, _comps in PREP_COMPS.items():
    for _c, _q in _comps:
        BATCH_FLOOR[_c] = BATCH_FLOOR.get(_c, D(0)) + _q * D("1.5")

# Minimum stock of any ingredient: enough for MIN_PORTIONS portions of the
# menu item that needs the most of it. Without this floor, a rarely used
# ingredient can stop at a level that is above "a few days of usage" (so no
# purchase is triggered) but below one portion (so the dish cannot be cooked):
# e.g. 0.099 kg of potato when Tas Kebabı needs 0.100 kg.
MIN_PORTIONS = 3
PORTION_FLOOR = {}
for _m, _recipe in menu_recipe.items():
    for _ing, _q in _recipe:
        PORTION_FLOOR[_ing] = max(PORTION_FLOOR.get(_ing, D(0)), _q * MIN_PORTIONS)


def pack(ing, qty):
    """Round a purchase quantity up to a realistic pack size."""
    if qty <= 0:
        return D(0)
    unit = ing_unit[ing]
    if unit == "pcs":
        step = 30 if ing == "EGG" else (50 if ing == "LAVASH" else 24)
    elif qty < 2:
        step = D("0.5")
    elif qty < 20:
        step = 1
    else:
        step = 5
    return q3(math.ceil(qty / D(step)) * D(step))


for b in BRANCH_RATE:
    for ing in ing_id:
        level = q3(max(usage(b, ing, YEAR_START) * (2 if ing in PREP else 4), PORTION_FLOOR.get(ing, D(0))))
        rows["branch_stock"].append((branch_id[b], ing_id[ing], level))

# ---------------------------------------------------------------------------
# Simulation state
# ---------------------------------------------------------------------------
on_hand = {(b, i): D(0) for b in BRANCH_RATE for i in ing_id}
reserved = {(b, i): D(0) for b in BRANCH_RATE for i in ing_id}
on_order = {(b, i): D(0) for b in BRANCH_RATE for i in ing_id}
events, ev_seq = [], itertools.count()
po_seq, batch_seq, order_seq = itertools.count(1), itertools.count(1), itertools.count(1)
pay_seq, refund_seq, txn_seq, review_seq = (itertools.count(1) for _ in range(4))
courier_trips = {c: [] for b in couriers for c in couriers[b]}     # [(dispatched, delivered)]
po_lines = {}             # (po_id, line_no) -> dict
po_info = {}              # po_id -> dict
orders = {}


def push(t, kind, data):
    heapq.heappush(events, (t, next(ev_seq), kind, data))


def move(t, b, ing, qty, kind, po=None, order=None, batch=None, note=None):
    qty = q3(qty)
    if qty == 0:
        return
    key = (b, ing)
    on_hand[key] += qty
    assert on_hand[key] >= 0, (t, b, ing, on_hand[key])
    rows["stock_movement"].append((branch_id[b], ing_id[ing], kind, qty, t,
                                   po[0] if po else None, po[1] if po else None, order, batch, note))


def available(b, ing):
    return on_hand[(b, ing)] - reserved[(b, ing)]


def wallet(c, kind, amount, t, payment=None, refund=None):
    amount = q2(amount)
    c["balance"] += amount
    assert c["balance"] >= 0, (c["id"], c["balance"])
    rows["wallet_transaction"].append((next(txn_seq), c["id"], kind, amount, t, payment, refund))


# Opening balances on 1 January ----------------------------------------------
opening = YEAR_START.replace(hour=6)
for b in BRANCH_RATE:
    for ing in ing_id:
        days = 3 if ing in PREP else 10
        qty = (max(usage(b, ing, YEAR_START) * days, PORTION_FLOOR.get(ing, D(0)) * 2)
               + (0 if ing in PREP else BATCH_FLOOR.get(ing, 0)))
        move(opening, b, ing, pack(ing, qty), "ADJUSTMENT", note="Opening balance")

# Recurring events -------------------------------------------------------------
day = YEAR_START.date()
while day <= T_END.date():
    for b in BRANCH_RATE:
        if day.weekday() in (0, 3):
            push(at(day, 8, 30), "po_check", b)
        push(at(day, 10, 0), "prep_check", b)
        if day.weekday() == 6:
            push(at(day, 23, 0), "waste", b)
        if day.day == 1 and day.month > 1:
            push(at(day, 7, 0), "count", b)
        lam = BRANCH_RATE[b] * MONTH_F[day.month] * WEEKDAY_F[day.weekday()]
        n = 0
        L = math.exp(-lam)     # Poisson by inversion
        p, u = 1.0, R.random()
        while True:
            p *= R.random()
            if p < L:
                break
            n += 1
        for _ in range(n):
            if R.random() < 0.45:
                t = at(day, 11, 30) + minutes(0, 165)
            else:
                t = at(day, 18, 0) + minutes(0, 268)
            push(t, "order_new", b)
        if R.random() < 0.04:                                    # an abandoned cart
            push(at(day, R.randint(10, 22), R.randint(0, 59)), "cart", b)
    day += dt.timedelta(days=1)
# The evening of 31 December: orders still open when the data is taken.
for b in BRANCH_RATE:
    for k in range(4):
        push(at(T_END.date(), 21, 50) + minutes(k * 9, k * 9 + 8), "order_new", b)
    push(at(T_END.date(), 22, 28), "order_new", b)
    push(at(T_END.date(), 20, 0), "plan_batches", b)


def pick_customer(b, t):
    pool = [c for c in cust if c["active"] and c["joined"] <= t and any(district_branch.get((c["city"], d)) == b
                                                                         for _, d in c["addresses"])]
    c = R.choices(pool, weights=[c["weight"] for c in pool])[0]
    addr = R.choice([(no, d) for no, d in c["addresses"] if district_branch.get((c["city"], d)) == b])
    return c, addr


def choose_lines(t):
    n = R.choices([k for k, _ in LINES_DIST], weights=[w for _, w in LINES_DIST])[0]
    items = [m for m in menu_pop if item_active(m, t)]
    chosen = []
    while len(chosen) < n:
        m = R.choices(items, weights=[menu_pop[x] for x in items])[0]
        if m not in chosen:
            chosen.append(m)
    return [(m, R.choice([1, 1, 2, 2, 3]) if m in BEVERAGES else R.choice([1, 1, 1, 2])) for m in chosen]


def needs(lines):
    need = {}
    for m, qty in lines:
        for ing, q in menu_recipe[m]:
            need[ing] = need.get(ing, D(0)) + q * qty
    return {k: q3(v) for k, v in need.items()}


def pay(o, c, method, amount, t):
    pid = next(pay_seq)
    rows["payment"].append((pid, o["id"], method, q2(amount), t))
    o["payments"].append({"id": pid, "method": method, "amount": q2(amount)})
    if method == "WALLET":
        wallet(c, "PAYMENT", -amount, t, payment=pid)
    return pid


def refund(o, c, p, amount, t, reason):
    rid = next(refund_seq)
    rows["refund"].append((rid, p["id"], q2(amount), t, reason))
    if p["method"] == "WALLET":
        wallet(c, "REFUND", amount, t, refund=rid)


# ---------------------------------------------------------------------------
# Event handlers
# ---------------------------------------------------------------------------
def h_order_new(t, b):
    c, (addr_no, district) = pick_customer(b, t)
    lines = choose_lines(t)
    need = needs(lines)
    if any(available(b, ing) < q for ing, q in need.items()):
        # Drop lines whose ingredients are short; the clerk offers the rest.
        lines = [(m, qty) for m, qty in lines
                 if all(available(b, ing) >= need.get(ing, 0) for ing, _ in menu_recipe[m])]
        need = needs(lines)
        if not lines or any(available(b, ing) < q for ing, q in need.items()):
            return
    oid = next(order_seq)
    created = t - minutes(1, 6)
    priced = [(m, qty, menu_price(m, t)) for m, qty in lines]
    subtotal = q2(sum(p * qty for _, qty, p in priced))
    fee = zone_fee(b, district, t)
    cancel = R.random() < 0.03
    camp_used, discount = None, D("0.00")
    for cp in camp:
        if cp["from"] <= t <= cp["to"] and cp["uses"] < cp["max"] and subtotal >= cp["min"] and R.random() < cp["chance"]:
            camp_used = cp
            discount = fee if cp["kind"] == "FREE_DELIVERY" else q2(subtotal * D(cp["pct"]) / 100)
            if not cancel:
                cp["uses"] += 1
            break
    total = q2((subtotal - discount + fee) * D("1.20"))
    o = {"id": oid, "branch": b, "customer": c, "addr": addr_no, "camp": camp_used, "status": "PLACED",
         "created": created, "placed": t, "promised": t + PROMISE, "dispatched": None, "delivered": None,
         "courier": None, "fee": fee, "subtotal": subtotal, "discount": discount, "total": total,
         "lines": priced, "need": need, "payments": []}
    orders[oid] = o
    for ing, q in need.items():
        reserved[(b, ing)] += q
    # Pay now (card or wallet) or at the door (cash).
    r = R.random()
    if c["wallet_user"] and r < 0.6:
        if c["balance"] < total and R.random() < 0.7:
            wallet(c, "TOP_UP", D(R.choice([250, 500, 750, 1000])) + (total // 250) * 250, t - minutes(3))
        if c["balance"] >= total:
            pay(o, c, "WALLET", total, t)
        elif c["balance"] >= 50:
            part = c["balance"].quantize(D("0.01"), ROUND_DOWN)
            pay(o, c, "WALLET", part, t)
            pay(o, c, "CARD", total - part, t)
        else:
            pay(o, c, "CARD", total, t)
    elif r < 0.75:
        pay(o, c, "CARD", total, t)
    else:
        o["cash"] = True
    if cancel:
        push(t + minutes(2, 8), "order_cancel", oid)
    else:
        push(t + minutes(2, 5), "order_prepare", oid)


def h_order_cancel(t, oid):
    o = orders[oid]
    o["status"], o["cancelled"] = "CANCELLED", t
    for ing, q in o["need"].items():
        reserved[(o["branch"], ing)] -= q
    for p in o["payments"]:
        refund(o, o["customer"], p, p["amount"], t, "Order cancelled before preparation")


def h_order_prepare(t, oid):
    o = orders[oid]
    o["status"] = "PREPARING"
    for ing, q in sorted(o["need"].items()):
        reserved[(o["branch"], ing)] -= q
        move(t, o["branch"], ing, -q, "ORDER_USAGE", order=oid)
    push(t + minutes(8, 15), "order_dispatch", oid)


def shift_couriers(b, t):
    part = "L" if t.hour < 16 else "D"
    return shifts.get((b, t.date(), part), [])


def h_order_dispatch(t, oid):
    o = orders[oid]
    cands = shift_couriers(o["branch"], t)
    load = {c: sum(1 for d0, d1 in courier_trips[c] if d0 <= t < d1) for c in cands}
    free = [c for c in cands if load[c] < 3]
    if not free:
        nxt = min(d1 for c in cands for d0, d1 in courier_trips[c] if d0 <= t < d1)
        push(nxt + dt.timedelta(minutes=1), "order_dispatch", oid)
        return
    c = min(free, key=lambda x: (load[x], x))
    ride = minutes(7, 22) if R.random() < 0.88 else minutes(25, 45)
    o.update(status="ON_THE_WAY", courier=c, dispatched=t)
    courier_trips[c].append((t, t + ride))
    push(t + ride, "order_deliver", oid)


def h_order_deliver(t, oid):
    o = orders[oid]
    o.update(status="DELIVERED", delivered=t)
    c = o["customer"]
    if o.get("cash"):
        pay(o, c, "CASH", o["total"], t)
    late = (t - o["promised"]).total_seconds() / 60
    if R.random() < 0.28:
        w = [25, 30, 30, 10, 5] if late > 10 else [2, 5, 13, 35, 45]
        when = t + minutes(10, 2000)
        if when <= T_END:
            rows["review"].append((next(review_seq), oid, R.choices([1, 2, 3, 4, 5], weights=w)[0],
                                   R.choice([None, "Lezzetli, sıcak geldi.", "Kurye çok kibardı.", "Biraz geç geldi.",
                                             "Porsiyon küçüktü.", "Her zamanki gibi harika.", "Soğuk geldi."]), when))
    if R.random() < (0.08 if late > 10 else 0.008) and o["payments"]:
        when = t + minutes(60, 2880)
        if when <= T_END:
            p = o["payments"][0]
            refund(o, c, p, q2(p["amount"] * D(str(round(R.uniform(0.15, 0.30), 2)))), when,
                   "Late delivery" if late > 10 else "Missing item")


def h_cart(t, b):
    c, (addr_no, _) = pick_customer(b, t)
    oid = next(order_seq)
    lines = [(m, qty, menu_price(m, t)) for m, qty in choose_lines(t)[:2]]
    orders[oid] = {"id": oid, "branch": b, "customer": c, "addr": addr_no, "camp": None, "status": "CART",
                   "created": t, "placed": None, "promised": None, "dispatched": None, "delivered": None,
                   "courier": None, "fee": D("0.00"), "discount": D("0.00"),
                   "subtotal": q2(sum(p * q for _, q, p in lines)), "lines": lines, "payments": []}


def h_po_check(t, b):
    by_sup = {}
    for ing in ing_id:
        if ing in PREP:
            continue
        u = usage(b, ing, t)
        if u == 0:
            continue
        sup = preferred[ing]
        if ing in offers and any(o[0] == CITY_PRODUCE[BRANCH_CITY[b]] for o in offers[ing]):
            sup = CITY_PRODUCE[BRANCH_CITY[b]]        # fresh produce from the local market
        lead = next(o[2] for o in offers[ing] if o[0] == sup)
        floor = BATCH_FLOOR.get(ing, D(0))
        portions = PORTION_FLOOR.get(ing, D(0))
        target = max(u * (lead + 7), portions * 2) + floor
        if on_hand[(b, ing)] + on_order[(b, ing)] < max(u * (lead + 4), portions) + floor:
            qty = pack(ing, target - on_hand[(b, ing)] - on_order[(b, ing)])
            if qty > 0:
                by_sup.setdefault(sup, []).append((ing, qty))
    for sup, lines in by_sup.items():
        po = next(po_seq)
        lead = next(o[2] for o in offers[lines[0][0]] if o[0] == sup)
        cancelled = R.random() < 0.012
        po_info[po] = {"supplier": sup, "branch": b, "at": t, "cancelled": cancelled, "lines": []}
        for no, (ing, qty) in enumerate(lines, 1):
            price = next(o[1] for o in offers[ing] if o[0] == sup)
            price = q2(price * D(str(round(R.uniform(0.97, 1.06), 3))))   # small price drift
            po_lines[(po, no)] = {"ing": ing, "qty": qty, "price": price, "received": D(0)}
            po_info[po]["lines"].append(no)
            if cancelled:
                continue
            on_order[(b, ing)] += qty
            due = at((t + dt.timedelta(days=lead)).date(), 9, 0) + minutes(0, 90)
            r = R.random()
            if r < 0.15:                      # two partial deliveries
                first = q3(qty * D(str(round(R.uniform(0.6, 0.8), 2))))
                push(due, "receipt", (po, no, first, False))
                push(due + dt.timedelta(days=R.randint(1, 3)), "receipt", (po, no, qty - first, True))
            elif r < 0.17:                    # short delivery, the rest never comes
                part = q3(qty * D(str(round(R.uniform(0.8, 0.95), 2))))
                push(due, "receipt", (po, no, part, True))
            else:
                push(due, "receipt", (po, no, qty, True))


def h_receipt(t, data):
    po, no, qty, last = data
    info, line = po_info[po], po_lines[(po, no)]
    b = info["branch"]
    move(t, b, line["ing"], qty, "RECEIPT", po=(po, no))
    line["received"] += qty
    on_order[(b, line["ing"])] -= qty
    if last:   # whatever has not arrived will not arrive
        on_order[(b, line["ing"])] -= line["qty"] - line["received"]


def plan_batch(t, b, p, n, complete_at):
    bid = next(batch_seq)
    rows["prep_batch"].append([bid, branch_id[b], ing_id[p], n, "COMPLETED" if complete_at else "PLANNED",
                               t, complete_at])
    return bid


def h_prep_check(t, b):
    for p in PREP:
        u = usage(b, p, t)
        portions = PORTION_FLOOR.get(p, D(0))
        if available(b, p) >= max(u * D("1.5"), portions):
            continue
        n = int(math.ceil((max(u * 3, portions * 2) - available(b, p)) / PREP_YIELD[p]))
        while n > 0 and any(available(b, comp) < q * n for comp, q in PREP_COMPS[p]):
            n -= 1
        if n <= 0:
            continue
        done = t + minutes(45, 90)
        bid = plan_batch(t, b, p, n, done)
        push(done, "batch_done", (bid, b, p, n))


def h_batch_done(t, data):
    bid, b, p, n = data
    for comp, q in PREP_COMPS[p]:
        move(t, b, comp, -q * n, "PREP_OUT", batch=bid)
    move(t, b, p, PREP_YIELD[p] * n, "PREP_IN", batch=bid)


def h_plan_batches(t, b):
    # Next day's production, planned but not done when the data is taken.
    for p in R.sample(list(PREP), 3):
        n = max(1, int(math.ceil(usage(b, p, t) * 6 / PREP_YIELD[p])))
        plan_batch(t, b, p, n, None)


def h_waste(t, b):
    for ing in ["TOMATO", "PARSLEY", "LETTUCE", "CUCUMBER", "GREEN-PEPPER", "LEMON"]:
        amount = q3(available(b, ing) * D(str(round(R.uniform(0.02, 0.06), 3))))
        if amount > D("0.05"):
            move(t, b, ing, -amount, "WASTE", note="Spoiled produce")


def h_count(t, b):
    for ing in R.sample([i for i in ing_id if i not in PREP], 3):
        diff = q3(on_hand[(b, ing)] * D(str(round(R.uniform(-0.02, 0.02), 3))))
        if diff < 0:
            diff = max(diff, -available(b, ing))
        if diff != 0:
            move(t, b, ing, diff, "ADJUSTMENT", note="Monthly stock count")


HANDLERS = {"order_new": h_order_new, "order_cancel": h_order_cancel, "order_prepare": h_order_prepare,
            "order_dispatch": h_order_dispatch, "order_deliver": h_order_deliver, "cart": h_cart,
            "po_check": h_po_check, "receipt": h_receipt, "prep_check": h_prep_check, "batch_done": h_batch_done,
            "plan_batches": h_plan_batches, "waste": h_waste, "count": h_count}

while events:
    t, _, kind, data = heapq.heappop(events)
    if t > T_END:
        break
    HANDLERS[kind](t, data)

# ---------------------------------------------------------------------------
# Turn the simulation state into rows
# ---------------------------------------------------------------------------
for po, info in po_info.items():
    lines = [po_lines[(po, no)] for no in info["lines"]]
    if info["cancelled"]:
        status = "CANCELLED"
    elif all(l["received"] == 0 for l in lines):
        status = "ORDERED"
    elif all(l["received"] == l["qty"] for l in lines):
        status = "RECEIVED"
    else:
        status = "PARTIALLY_RECEIVED"
    rows["purchase_order"].append((po, sup_id[info["supplier"]], branch_id[info["branch"]], info["at"], status))
    for no in info["lines"]:
        l = po_lines[(po, no)]
        rows["po_line"].append((po, no, ing_id[l["ing"]], l["qty"], l["price"]))

# An order is written with subtotal 0 and discount 0. The line trigger
# (order_line_subtotal) builds the subtotal from the lines; the discount is set
# afterwards by one UPDATE, as place_order does in the live system. Written with
# its discount first, an order would break the CHECK discount <= subtotal +
# delivery_fee whenever the trigger has seen only some of its lines.
discount_rows = []
for o in orders.values():
    status = o["status"]
    rows["customer_order"].append((
        o["id"], o["customer"]["id"], o["addr"], branch_id[o["branch"]],
        o["camp"]["id"] if o["camp"] else None, o["courier"], status, o["created"],
        o["placed"], o["promised"], o["dispatched"], o["delivered"],
        o["fee"], D("0.00"), D("0.00")))
    for no, (m, qty, price) in enumerate(o["lines"], 1):
        rows["order_line"].append((o["id"], no, menu_id[m], qty, price))
    if o["discount"] != 0:
        discount_rows.append((o["id"], o["discount"]))

reserved_rows = [(branch_id[b], ing_id[i], q3(v)) for (b, i), v in reserved.items() if v != 0]

# ---------------------------------------------------------------------------
# SQL output
# ---------------------------------------------------------------------------
COLUMNS = {
    "branch": "branch_id, code, name, city, district, address, phone",
    "delivery_zone": "branch_id, district, delivery_fee",
    "employee": "employee_id, branch_id, manager_id, kind, full_name, phone, hire_date, monthly_wage",
    "courier": "employee_id, vehicle_type, licence_plate",
    "cook": "employee_id, kitchen_station",
    "courier_shift": "shift_id, courier_id, starts_at, ends_at",
    "customer": "customer_id, full_name, phone, email, created_at",
    "customer_address": "customer_id, address_no, label, city, district, street",
    "category": "category_id, name",
    "menu_item": "menu_item_id, code, name, category_id, menu_price, is_active",
    "ingredient": "ingredient_id, code, name, unit, batch_yield",
    "recipe_line": "menu_item_id, ingredient_id, quantity_per_portion",
    "prep_recipe_line": "prepared_id, component_id, quantity_per_batch",
    "supplier": "supplier_id, name, city, phone, email",
    "supplier_offer": "supplier_id, ingredient_id, price, lead_time_days, is_preferred",
    "branch_stock": "branch_id, ingredient_id, reorder_level",
    "purchase_order": "po_id, supplier_id, branch_id, ordered_at, status",
    "po_line": "po_id, line_no, ingredient_id, ordered_qty, unit_price",
    "prep_batch": "batch_id, branch_id, ingredient_id, batches, status, planned_at, completed_at",
    "campaign": "campaign_id, code, kind, percent_off, min_subtotal, valid_from, valid_to, max_uses",
    "customer_order": "order_id, customer_id, address_no, branch_id, campaign_id, courier_id, status, created_at, "
                      "placed_at, promised_at, dispatched_at, delivered_at, delivery_fee, subtotal, discount",
    "order_line": "order_id, line_no, menu_item_id, quantity, unit_price",
    "payment": "payment_id, order_id, method, amount, paid_at",
    "refund": "refund_id, payment_id, amount, refunded_at, reason",
    "wallet_transaction": "txn_id, customer_id, kind, amount, created_at, payment_id, refund_id",
    "review": "review_id, order_id, rating, comment, created_at",
    "stock_movement": "branch_id, ingredient_id, kind, quantity, moved_at, po_id, po_line_no, order_id, batch_id, note",
}
IDENTITY = {"branch", "employee", "courier_shift", "customer", "category", "menu_item", "ingredient", "supplier",
            "purchase_order", "prep_batch", "campaign", "customer_order", "payment", "refund",
            "wallet_transaction", "review"}
ID_COL = {t: COLUMNS[t].split(",")[0] for t in IDENTITY}


def lit(v):
    if v is None:
        return "NULL"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, D)):
        return str(v)
    if isinstance(v, dt.datetime):
        return "'" + v.strftime("%Y-%m-%d %H:%M:%S+03") + "'"
    if isinstance(v, dt.date):
        return "'" + v.isoformat() + "'"
    return "'" + str(v).replace("'", "''") + "'"


def insert(out, table, data, chunk=500):
    if not data:
        return
    override = " OVERRIDING SYSTEM VALUE" if table in IDENTITY else ""
    for k in range(0, len(data), chunk):
        out.append(f"INSERT INTO {table} ({COLUMNS[table]}){override} VALUES")
        out.append(",\n".join("  (" + ", ".join(lit(v) for v in r) + ")" for r in data[k:k + chunk]) + ";")


rows["stock_movement"].sort(key=lambda r: r[4])     # time order: the trigger replays the ledger
out = [
    "-- Part D: sample data for 1 January - 31 December 2026.",
    "-- GENERATED by seed/generate_seed.py -- do not edit by hand; change the generator and run it again.",
    "",
    "SET search_path = food;",
    "BEGIN;",
    "",
]
for table in ["branch", "delivery_zone"]:
    insert(out, table, rows[table])
managers = [r for r in rows["employee"] if r[2] is None]
insert(out, "employee", managers + [r for r in rows["employee"] if r[2] is not None])
for table in ["courier", "cook", "courier_shift", "customer", "customer_address", "category", "menu_item",
              "ingredient", "recipe_line", "prep_recipe_line", "supplier", "supplier_offer", "branch_stock",
              "purchase_order", "po_line", "prep_batch", "campaign", "customer_order", "order_line"]:
    insert(out, table, rows[table])
# Discounts after the lines (see discount_rows above), before the payments:
# the payment trigger compares each payment with the order total.
out.append("-- Campaign discounts, set once every line is in and the subtotal is complete.")
out.append("UPDATE customer_order o SET discount = v.discount FROM (VALUES\n" +
           ",\n".join(f"  ({i}, {d})" for i, d in discount_rows) +
           "\n) AS v(order_id, discount)\nWHERE o.order_id = v.order_id;")
for table in ["payment", "refund", "wallet_transaction", "review"]:
    insert(out, table, rows[table])
out.append("\n-- Stock ledger in time order; trigger stock_movement_apply builds branch_stock.on_hand from it.")
insert(out, "stock_movement", rows["stock_movement"])

out.append("""
-- Values that follow from the rows above.
UPDATE po_line l
   SET received_qty = coalesce((SELECT sum(m.quantity) FROM stock_movement m
                                WHERE m.po_id = l.po_id AND m.po_line_no = l.line_no), 0);
UPDATE customer c
   SET wallet_balance = coalesce((SELECT sum(w.amount) FROM wallet_transaction w
                                  WHERE w.customer_id = c.customer_id), 0);
""")
if reserved_rows:
    out.append("-- Ingredients reserved by orders that are placed but not yet being prepared.")
    out.append("UPDATE branch_stock s SET reserved = v.qty FROM (VALUES\n" +
               ",\n".join(f"  ({a}, {b}, {c})" for a, b, c in reserved_rows) +
               "\n) AS v(branch_id, ingredient_id, qty)\nWHERE s.branch_id = v.branch_id AND s.ingredient_id = v.ingredient_id;")
out.append("-- Identity columns continue after the generated ids.")
out.append("DO $$\nBEGIN")
for t in sorted(IDENTITY):
    out.append(f"  PERFORM setval(pg_get_serial_sequence('food.{t}', '{ID_COL[t]}'), (SELECT max({ID_COL[t]}) FROM {t}));")
out.append("END $$;")

# Only this project's tables: a bare ANALYZE also visits the system catalogs,
# and a role that is not a superuser gets a "permission denied" warning there.
out.append("\n-- Fresh statistics after the bulk load, so that the checks below get good plans.\n"
           "ANALYZE " + ", ".join(rows) + ";")
out.append(r"""
-- ---------------------------------------------------------------------------
-- Consistency checks: the build fails if any ledger disagrees with its balance.
-- ---------------------------------------------------------------------------
DO $$
DECLARE
  n bigint;
BEGIN
  SELECT count(*) INTO n FROM branch_stock s
   WHERE s.on_hand <> coalesce((SELECT sum(m.quantity) FROM stock_movement m
                                WHERE m.branch_id = s.branch_id AND m.ingredient_id = s.ingredient_id), 0);
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % stock rows differ from their movements (BR6)', n; END IF;

  SELECT count(*) INTO n FROM customer_order o
   WHERE o.subtotal <> coalesce((SELECT sum(l.quantity * l.unit_price) FROM order_line l WHERE l.order_id = o.order_id), 0);
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % orders whose subtotal differs from their lines (BR9)', n; END IF;

  SELECT count(*) INTO n FROM customer_order o
   WHERE (SELECT coalesce(sum(p.amount), 0) FROM payment p WHERE p.order_id = o.order_id) > o.total;
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % orders paid above their total (BR9)', n; END IF;

  SELECT count(*) INTO n FROM customer_order o
   WHERE o.status = 'DELIVERED'
     AND (SELECT coalesce(sum(p.amount), 0) FROM payment p WHERE p.order_id = o.order_id) <> o.total;
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % delivered orders not fully paid', n; END IF;

  SELECT count(*) INTO n FROM payment p
   WHERE (SELECT coalesce(sum(r.amount), 0) FROM refund r WHERE r.payment_id = p.payment_id) > p.amount;
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % payments refunded above their amount (BR9)', n; END IF;

  SELECT count(*) INTO n FROM payment p
   WHERE p.method = 'WALLET'
     AND NOT EXISTS (SELECT 1 FROM wallet_transaction w WHERE w.payment_id = p.payment_id AND w.amount = -p.amount);
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % wallet payments without a matching wallet transaction', n; END IF;

  SELECT count(*) INTO n FROM customer_order o
   JOIN campaign c ON c.campaign_id = o.campaign_id
   WHERE o.placed_at NOT BETWEEN c.valid_from AND c.valid_to OR o.subtotal < c.min_subtotal;
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % orders use a campaign outside its rules', n; END IF;

  SELECT count(*) INTO n FROM campaign c
   WHERE (SELECT count(*) FROM customer_order o WHERE o.campaign_id = c.campaign_id
            AND o.status NOT IN ('CART', 'CANCELLED')) > c.max_uses;
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % campaigns used above their maximum', n; END IF;

  -- BR5: at every dispatch the courier has an open shift and carries at most 3 orders.
  SELECT count(*) INTO n FROM customer_order o
   WHERE o.dispatched_at IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM courier_shift s WHERE s.courier_id = o.courier_id
                       AND o.dispatched_at >= s.starts_at AND (s.ends_at IS NULL OR o.dispatched_at < s.ends_at));
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % dispatches outside a shift (BR5)', n; END IF;

  SELECT count(*) INTO n FROM customer_order o
   WHERE o.dispatched_at IS NOT NULL
     AND (SELECT count(*) FROM customer_order x WHERE x.courier_id = o.courier_id
            AND x.dispatched_at <= o.dispatched_at
            AND (x.delivered_at IS NULL OR x.delivered_at > o.dispatched_at)) > 3;
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % dispatches above 3 orders per courier (BR5)', n; END IF;

  SELECT count(*) INTO n FROM customer_order o
   JOIN customer_address a ON a.customer_id = o.customer_id AND a.address_no = o.address_no
   JOIN branch b ON b.branch_id = o.branch_id
   WHERE a.city <> b.city;
  IF n > 0 THEN RAISE EXCEPTION 'seed check: % orders delivered outside the branch city', n; END IF;
END $$;

COMMIT;
""")

OUT.write_text("\n".join(out) + "\n", encoding="utf-8")

# Volume report -----------------------------------------------------------------
st = {}
for o in orders.values():
    st[o["status"]] = st.get(o["status"], 0) + 1
print(f"wrote {OUT}")
for t, v in rows.items():
    print(f"  {t:20s} {len(v):6d}")
print("  order status:", dict(sorted(st.items())))
print("  campaign uses:", {c["code"]: f'{c["uses"]}/{c["max"]}' for c in camp})
