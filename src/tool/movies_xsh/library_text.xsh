##! HTML template text for the movie library page, transcribed
##! verbatim from the Python generator's template strings.

## Inline stylesheet for the generated page.
export const CSS_TEXT: Str = r"""
    :root {
        --bg: #f8f9fa;
        --text: #212529;
        --accent: #4a90e2;
        --card-bg: #ffffff;
        --border: #e9ecef;
    }
    body {
        font-family: 'Inter', -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
        background-color: var(--bg);
        color: var(--text);
        margin: 0;
        padding: 40px 20px;
        display: flex;
        justify-content: center;
        line-height: 1.5;
    }
    .container {
        max-width: 1300px;
        width: 100%;
    }
    h1 {
        font-weight: 800;
        font-size: 2.25rem;
        margin-bottom: 1rem;
        text-align: center;
        letter-spacing: -0.025em;
        color: #111;
    }
    .filter-bar {
        display: flex;
        flex-wrap: wrap;
        gap: 8px;
        margin-bottom: 20px;
        justify-content: center;
    }
    .pill {
        display: inline-flex;
        align-items: center;
        padding: 4px 12px;
        background: var(--accent);
        color: white;
        border-radius: 20px;
        font-size: 0.8rem;
        font-weight: 500;
        cursor: pointer;
        transition: opacity 0.2s;
    }
    .pill:hover { opacity: 0.8; }
    .pill .remove {
        margin-left: 6px;
        font-weight: bold;
        opacity: 0.7;
    }
    table {
        width: 100%;
        border-collapse: separate;
        border-spacing: 0;
        background: var(--card-bg);
        border-radius: 12px;
        overflow: hidden;
        box-shadow: 0 10px 30px rgba(0,0,0,0.04);
        border: 1px solid var(--border);
    }
    th {
        text-align: left;
        background-color: #fdfdfd;
        color: #6c757d;
        font-weight: 600;
        font-size: 0.75rem;
        text-transform: uppercase;
        padding: 16px 24px;
        border-bottom: 1px solid var(--border);
        letter-spacing: 0.05em;
        cursor: pointer;
        user-select: none;
        position: relative;
    }
    th:hover { background-color: #f5f5f5; }
    th::after {
        content: '↕';
        position: absolute;
        right: 10px;
        opacity: 0.3;
    }
    td {
        padding: 16px 24px;
        border-bottom: 1px solid var(--border);
        font-size: 0.9rem;
    }
    tr:last-child td {
        border-bottom: none;
    }
    tr:hover {
        background-color: #fcfcfc;
    }
    .poster {
        width: 50px;
        height: 75px;
        object-fit: cover;
        border-radius: 4px;
        background: #eee;
        box-shadow: 0 2px 5px rgba(0,0,0,0.1);
    }
    .badge {
        display: inline-block;
        padding: 3px 8px;
        border-radius: 6px;
        font-size: 0.75rem;
        font-weight: 500;
        background: #f1f3f5;
        color: #495057;
        cursor: pointer;
        transition: background 0.2s;
    }
    .badge:hover { background: #e9ecef; }
    .res { background: #e7f5ff; color: #1971c2; }
    .codec { background: #f3f0ff; color: #6741d9; }
    .duration { font-variant-numeric: tabular-nums; color: #868e96; }""" + "\n    "

## Page head before the stylesheet.
export const HTML_HEAD_A: Str = r"""<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Movie Library</title>
    <style>"""

## Page head after the stylesheet through the table body open.
export const HTML_HEAD_B: Str = r"""</style>
</head>
<body>
    <div class="container">
        <h1>Movie Library</h1>
        <div class="filter-bar" id="filterBar"></div>
        <table id="movieTable">
            <thead>
                <tr>
                    <th>Poster</th>
                    <th onclick="sortTable(1)">File Name</th>
                    <th onclick="sortTable(2)">Year</th>
                    <th onclick="sortTable(3)">Director</th>
                    <th onclick="sortTable(4)">Size</th>
                    <th onclick="sortTable(5)">Video Quality</th>
                    <th onclick="sortTable(6)">Audio Codec</th>
                    <th onclick="sortTable(7)">Duration</th>
                </tr>
            </thead>
            <tbody>""" + "\n    "

## Page tail after the movie rows.
export const HTML_TAIL: Str = r"""
            </tbody>
        </table>
    </div>
    <script>
        let filters = {};
        let sortCol = -1;
        let sortAsc = true;

        function addFilter(colIndex, value) {
            filters[colIndex] = value;
            renderFilters();
            applyFilters();
        }

        function removeFilter(colIndex) {
            delete filters[colIndex];
            renderFilters();
            applyFilters();
        }

        function renderFilters() {
            const bar = document.getElementById('filterBar');
            bar.innerHTML = '';
            for (let col in filters) {
                const pill = document.createElement('div');
                pill.className = 'pill';
                pill.innerHTML = `${filters[col]} <span class="remove" onclick="event.stopPropagation(); removeFilter(${col})">✕</span>`;
                bar.appendChild(pill);
            }
        }

        function applyFilters() {
            const rows = document.querySelectorAll('#movieTable tbody tr');
            rows.forEach(row => {
                let visible = true;
                for (let col in filters) {
                    const cellText = row.cells[col].innerText;
                    if (!cellText.includes(filters[col])) {
                        visible = false;
                        break;
                    }
                }
                row.style.display = visible ? '' : 'none';
            });
        }

        function sortTable(n) {
            const table = document.getElementById("movieTable");
            const tbody = table.tBodies[0];
            const rows = Array.from(tbody.rows);

            sortAsc = (sortCol === n) ? !sortAsc : true;
            sortCol = n;

            rows.sort((a, b) => {
                const cellA = a.cells[n];
                const cellB = b.cells[n];

                let valA = cellA.dataset.sort || cellA.innerText.toLowerCase();
                let valB = cellB.dataset.sort || cellB.innerText.toLowerCase();

                const numA = parseFloat(valA);
                const numB = parseFloat(valB);

                if (!isNaN(numA) && !isNaN(numB)) {
                    return sortAsc ? numA - numB : numB - numA;
                }

                return sortAsc ? valA.localeCompare(valB) : valB.localeCompare(valA);
            });

            rows.forEach(row => tbody.appendChild(row));
        }
    </script>
</body>
</html>""" + "\n    "
