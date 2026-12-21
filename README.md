# Lounasmenu

Verkkosivu, joka näyttää kuluvan päivän lounaslistat: Dylan Böle, Akhanda Food and Bar, The Schnitzel, Ravintola Kamu, Ravintola Iso Paja, Food & Co Linkki, Antell Akavatalo, Ratamestari, Ravintola Piano, Ravintola Studio10, Limone Tripla, Ravintola Vaunu, Ravintola Vire, Ravintola Akseli, Factory Pasila ja Ravintola Päättäri.

GitHub Actions hakee listat kerran tunnissa ja julkaisee sivun GitHub Pagesissa.

## Käyttöönotto

1. Luo GitHubissa uusi julkinen repositorio nimellä `lounasmenu`. Älä lisää siihen valmiita tiedostoja.
2. Valitse repositorion etusivulla **uploading an existing file** ja raahaa sivulle kaikki tämän kansion sisältö, myös `.github`-kansio. Paina **Commit changes**.
3. Avaa **Settings → Pages** ja valitse kohtaan **Source** vaihtoehto **GitHub Actions**.
4. Avaa **Actions → Päivitä lounaslistat** ja paina **Run workflow**. Ensimmäinen, automaattisesti käynnistynyt ajo voi näkyä epäonnistuneena, koska Pages ei ollut vielä päällä.
5. Kun ajo on valmis, sivu on osoitteessa `https://KÄYTTÄJÄNIMI.github.io/lounasmenu/`.

Listat voi hakea heti uudelleen: **Actions → Päivitä lounaslistat → Run workflow**.

## Tiedostot

| Tiedosto | Tehtävä |
| --- | --- |
| `ravintolat.json` | Ravintolat, niiden katuosoitteet ja listojen verkko-osoitteet |
| `hae-listat.ps1` | Hakee listat ja tallentaa ne tiedostoon `sivu/listat.json` |
| `sivu/index.html` | Selaimessa näkyvä sivu |
| `.github/workflows/paivita.yml` | Ajastus ja julkaisu |

## Hyvä tietää

- Akhandan listassa on vain viikonpäivät, joten sivu ei tunnista sen poikkeuksia, kuten arkipyhiä.
- Sivu näyttää vain selitteessä olevat merkinnät. Muut merkinnät, kuten A (allergeeneja), ILM, KM ja VS, jätetään pois.
- Studio10:n, Päättärin, Vaunun, Akselin ja Factoryn henkilökunta kirjoittaa listat käsin. Jos kirjoitustapa muuttuu paljon, jokin ruoka voi näkyä väärin.
- Lounasajat ovat normaaleja aukioloaikoja. Poikkeukset näkyvät ravintoloiden omilla sivuilla.
- Jos ravintola vaihtaa listapalvelua tai uudistaa sivunsa, haku voi lakata toimimasta. Silloin sivu kertoo, ettei haku onnistunut.
