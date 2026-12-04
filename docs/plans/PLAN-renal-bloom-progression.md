# Bloom-alapú haladás a veseműködés témakörben

| Feltétel | Ellenőrzés |
| --- | --- |
| Csak a szerver által szintfelmérésre kiválasztott, kiértékelhető kérdés számít, szintenkénti belépésenként egyszer. | Szerveroldali regressziós és integrációs teszt. |
| Helyes válasz +1 pont. Hibás válasz −2 pont, legalább nulláig. A jogosult helyes válasz szakítja meg a hibasorozatot. | Egységteszt és mentett állapot ellenőrzése. |
| 20 nettó pont után van előrelépés, ha a következő szinten elérhető kétnyelvű, kiértékelhető feladat. A felső határ 4. | Integrációs teszt és a következő kiszolgált kérdés Bloom-szintje. |
| Három jogosult hiba után egy szint visszalépés történik, legfeljebb az 1. szintig. Az ajánlás a hibákból választ résztémát, és az új szinthez ad gyakorlást. | Integrációs teszt ugyanabban a menetben a mentett szinttel, a kérdésválasztással és az ajánlással. |
| Az esedékes és előfeltétel-ismétlés megőrzi a pontokat és a hibasorozatot. A magasabb szint újból elérhető, a korábbi csúcsszint és az előzmények megmaradnak. | Pontozási, szintváltási és ismétlési tesztek. |
| Az összefoglaló mutatja a megerősített szintet és a váltás okát, és elindítja a célzott gyakorlást. A kérdéskészlet kifogyásakor ismétlést ajánl. | Flutter-tesztek és magyar, angol böngészős próba. |
| Az újrabelépés a mentett állapotot mutatja. A várakozó offline válasz látszik, az ismételt vagy régi nyugta nem írhatja felül a frissebb haladást. | Szerver- és Flutter-regresszió, kétnyelvű újrabelépési próba. |
| A hallgatók mindkét nyelven végigjárják az előrelépés, a célzott alapozás és a magasabb szint újbóli elérésének útját. A választást saját szavaikkal megindokolják. | Megfigyelt hallgatói próba mindkét nyelven. |

## Kérdésbank

A korábbi helyi példányban hét aktív, kétnyelvű, kiértékelhető kérdés volt közvetlenül a veseműködés témakör alatt. Mind a hét az 1. szintre tartozott. A pilot adatbázisában a kérdések azonosítója és a hozzájuk tartozó előzmények megmaradnak a résztémákhoz rendeléskor.

| Résztéma | 1. Felidézés | 2. Megértés | 3. Alkalmazás | 4. Elemzés |
| --- | ---: | ---: | ---: | ---: |
| Glomeruláris filtráció | 9 | 9 | 9 | 3 |
| Tubuláris transzport és vízháztartás | 9 | 9 | 9 | 3 |
| Vizeletlelet és vesefunkció | 8 | 8 | 8 | 3 |
| **Témakör összesen** | **26** | **26** | **26** | **9** |

A külön helyi Bloom-adatbázisban mind a 87 feladat aktív. Mindegyiknek van magyar és angol kérdésszövege és válaszlehetősége, a szerver mindegyik megoldókulcsot elfogadta. Az 1–3. szinten 24 helyes és két hibás válasz a legszigorúbb elszámolás mellett is eléri a 20 nettó pontot. A teljes témakörön át gyűlnek a pontok. Az egyes résztémák saját készletei önmagukban a küszöb alatt maradnak. A 4. szint a pilot felső határa. Ott a kilenc feladat felhasználása után elindítható ismétlés marad.

Az 1. szint tények, képletek vagy képletelemek felidézését kéri. A 2. szint összefüggés magyarázatát vagy értelmezését kéri. A 3. szinten egy megadott helyzetben kell számítást vagy élettani szabályt alkalmazni. A 4. szinten több megfigyelésből kell szétválasztani a magyarázatokat. [A Bloom-szintek meghatározása](https://www.bu.edu/provost/files/2013/10/Anderson-Krathwohl-Revision-to-Blooms-Taxonomy-of-Educational-Objectives.pdf)

A filtrációs és tubuláris feladatokhoz az OpenStax élettani fejezetét használtam. A vizeletüledéknél pontosítottam a granuláris cilinderek jelentését. A frakcionális nátriumürítés magyarázata figyelembe veszi a vízhajtók hatását. [Veseélettan](https://openstax.org/books/anatomy-and-physiology-2e/pages/25-chapter-review) · [Vizeletmikroszkópia és akut vesekárosodás](https://pmc.ncbi.nlm.nih.gov/articles/PMC2572284/) · [A frakcionális ürítés pontosságának vizsgálata](https://pubmed.ncbi.nlm.nih.gov/17900456/)

A pilot tartalmához először a [résztémákat és a meglévő kérdések besorolását](../../data/question_batches/arbormed-renal-bloom-topics.sql), majd az [új kérdésbankot](../../data/question_batches/arbormed-renal-bloom-questions.sql) kell betölteni. A Bloom-pontozást a témakör `bloom_progression` beállítása kapcsolja be. A szintfelméréshez választásos és igaz–hamis kérdések használhatók magyar és angol tartalommal.

## Regressziós ellenőrzés

- 70 célzott szerverteszt futott sikeresen. A PostgreSQL-teszt ugyanabban a menetben ellenőrzi a mentett szintet és csúcsszintet, a kiszolgált kérdés szintjét, az ajánlott résztémát, valamint a régi válasz és nyugta feldolgozását. [Integrációs tesztek](../../services/backend/test/integration/quizSubmissions.test.js) · [Pontozási tesztek](../../services/backend/test/unit/services/bloomProgression.test.js)
- A teljes Flutter-tesztkészlet 696 tesztje átment. A célzott teszt mindkét nyelven a választott alapozó kérdésre kattint, majd visszalép a szintfelmérő gyakorlásba. A vezérlőteszt ellenőrzi a várakozó offline válasz és a frissebb szintet megőrző késői nyugta esetét. [Felületi tesztek](../../apps/student_app/test/features/quiz/quiz_route_audit_test.dart) · [Nyugta és szintállapot](../../apps/student_app/test/services/quiz_controller_test.dart)
- A helyi technikai próba Chrome-ban, angolul asztali és magyarul telefonos méreten futott végig. Nyelvenként 26 különböző feladatból 24 helyes válasz és két hiba után jelent meg a 2. szint. A glomeruláris filtráció három egymást követő hibája után az 1. szintre állt vissza a gyakorlás, és ezen a szinten a glomeruláris filtráció feladata nyílt meg. Az alapozásból vissza lehetett térni a szintfelméréshez. A következő előrelépés után friss bejelentkezéssel a 2. szintű kérdés nyílt meg. A technikai próba külön ellenőrző fiókokkal zajlott.
- A négy eredményképernyőt független vizuális ellenőrzés is áttekintette. Mindkét nyelven látható volt az aktuális szint, a váltás oka és az elindítható következő gyakorlat.

## Hallgatói próba

Mindkét nyelvnél friss fiókkal a teljes veseműködés témakörében kezdj. Az első emelkedés után a magasabb szintű kérdés megjelenését, három egymást követő hibánál az ajánlott résztémát figyeld meg. Várd meg, amíg a résztvevő elmondja, mit gyakorolna és miért, majd maga indítja el a gyakorlatot. Az alapozás után folytassa a szintfelmérést, lépjen vissza a magasabb szintre, majd jelentkezzen ki és be ugyanazzal a fiókkal. A próba feljegyzésében nyelvenként rögzítsd a választott résztémát, a résztvevő indoklását, az önálló indítást és az újrabelépés után megjelenő szintet.

**Eredmény, 2026. december 4.** A magyar és angol próbáról kapott összesített visszajelzés szerint a folyamat hallgatói oldalon végig jól működött, az ajánlás értelmezésétől és az alapozás indításától a mentett szinttel való folytatásig.
