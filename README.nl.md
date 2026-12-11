# ⚡ FJL Core: Nederlandse uitleg

🇬🇧 [English README](README.md)

FJL Core is een klein programma (één Zig-binary, zonder afhankelijkheden) waarmee AI-agents razendsnel in je eigen notities zoeken, zonder dat die notities naar de cloud gaan.

## Wanneer gebruik je FJL?

**Wel geschikt:**

* Je hebt een map met `.md`- of `.txt`-notities (projectdocumentatie, klantinfo, vergadernotities, een kennisbank) en je wilt dat je agent daar antwoorden uit haalt.
* De notities bevatten gevoelige gegevens, zoals e-mailadressen of API-keys. Met `no_pii` zijn die weggelaten voordat de agent de resultaten ziet.
* Je wilt geen vector-database, Python-omgeving of cloudabonnement, maar één klein programma dat lokaal draait.
* Je wilt een terugval op het web: `@MEM.AUTO` zoekt eerst lokaal en stuurt alleen bij geen resultaat de zoekterm (nooit je bestanden) naar de Europese zoekindex.

**Minder geschikt:**

* **Zoeken op betekenis:** FJL zoekt op woorden en woordverbanden, niet op betekenis. Zoek je "auto", dan vindt hij geen regel waarin alleen "voertuig" staat. Daarvoor heb je embeddings of een vector-database nodig.
* **Andere bestandstypen:** PDF's, Word-bestanden en databases leest FJL niet, alleen `.md` en `.txt`.
* **Heel grote archieven:** de cache bevat alle gefilterde regels in één bestand. Duizenden notities gaan prima, miljoenen niet.

## Hoe werkt het?

```fjl
@MEM.LOCAL -> QUERY "rotterdam" | PATH "./docs" | FILTER human_only, no_pii | LIMIT 5
```

1. **Opdracht lezen:** waar zoeken (`@MEM.LOCAL`, `@MEM.MESH` of `@MEM.AUTO`), op welk woord, in welke map, met welke filters en hoeveel resultaten.
2. **Cache controleren:** staat er een `fjl.cache` in de map die nog klopt met de bestanden en de filters? Dan worden de regels direct daaruit geladen.
3. **Anders bestanden lezen en filteren:** FJL leest alle `.md`- en `.txt`-bestanden en filtert elke regel:
   * `human_only` gooit typische AI-zinnen weg ("In conclusion…", "delve into") en tekst die zichzelf steeds herhaalt.
   * `no_pii` vervangt e-mailadressen, IP-adressen, API-keys en telefoonnummers door `[REDACTED_…]`.

   Daarna slaat FJL de gefilterde regels op in een nieuwe `fjl.cache`.
4. **Woordverbanden leren** (spiking-modus, standaard aan): FJL telt welke woorden vaak samen voorkomen. Zoek je "rotterdam" en staat "haven" er vaak bij, dan krijgen regels met "haven" extra punten.
5. **Scoren en sorteren:** een regel met het zoekwoord krijgt 100 punten, elk verwant woord +40. De beste regels (`LIMIT`) komen terug, met bestandsnaam en regelnummer.
6. **Terugval (alleen `@MEM.AUTO`):** vindt FJL lokaal niets, dan stuurt hij alleen de zoekterm naar `api.fajaede.eu`. Ook die resultaten gaan lokaal door de filters.

De filters zijn heuristieken: ze vangen veelvoorkomende patronen, maar bieden geen garantie dat alle AI-tekst of alle gevoelige gegevens worden herkend.

## Hoe gebruik je het in de praktijk?

* **Met een AI-agent:** koppel FJL via de MCP-server (`mcp/fjl_mcp.py`) aan Claude, Cursor of een andere MCP-client. Je vraagt dan gewoon "zoek in mijn notities naar Rotterdam" en de agent stuurt zelf de FJL-opdracht. Zie [Plug & Play with AI Agents](README.md#-plug--play-with-ai-agents-mcp-server).
* **In de terminal:**

  ```bash
  ./zig-out/bin/fjl '@MEM.LOCAL -> QUERY "rotterdam" | PATH "./docs" | FILTER human_only, no_pii | LIMIT 5'
  ```

* **Cache vernieuwen:** gebeurt vanzelf als notities veranderen. Wil je het afdwingen, voeg dan `| REBUILD` toe.

Installatie, voorgebouwde binaries en benchmarks staan in de [Engelse README](README.md).
