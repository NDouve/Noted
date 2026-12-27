// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The Sheet box's formula engine and data, without Flutter.
library;

export 'package:noted_core/sheet.dart'
    show
        // The formula engine.
        BlankValue,
        BooleanValue,
        CalculationResult,
        CalculationStatus,
        CellAddress,
        CellContent,
        CellRange,
        CellValue,
        CellVisitor,
        CellsMoved,
        ColumnsDeleted,
        ColumnsInserted,
        DateValue,
        ErrorValue,
        Formula,
        FormulaCall,
        FormulaContent,
        FormulaError,
        FormulaLimits,
        FormulaReference,
        NumberValue,
        ReferenceEdit,
        RowsDeleted,
        RowsInserted,
        SheetCalculation,
        SheetDeleted,
        SheetRenamed,
        SheetSource,
        TextValue,
        columnLetters,
        editTouchesFormula,
        evaluateWindow,
        maxColumns,
        maxRows,
        offsetFormula,
        quoteSheetName,
        rewriteFormula,
        sheetFunctionNames,
        // The box's data.
        SheetAlignment,
        SheetCell,
        SheetData,
        SheetFormatKind,
        SheetLimits,
        SheetNumberFormat,
        SheetRefusalReason,
        SheetRow,
        SheetStyle,
        ShownValues,
        Worksheet,
        changedCells,
        formatValue,
        isSheetName,
        keepResults,
        opaqueText,
        pendingText,
        styleWithAlignment,
        styleWithBold,
        styleWithFormat;

export 'src/model/csv_writer.dart' show SheetExport, sheetToCsv;
export 'src/model/excel_formula.dart' show formulaFromExcel;
export 'src/model/sheet_builder.dart';
export 'src/model/sheet_clip.dart' show SheetClip, copyCells;
export 'src/model/sheet_codec.dart' show SheetCodec;
export 'src/model/sheet_commands.dart';
export 'src/model/sheet_draft.dart';
export 'src/model/sheet_edit.dart' show SheetEdit;
export 'src/model/sheet_file.dart' hide firstCapOver;
export 'src/model/sheet_table.dart' show SheetTable;
export 'src/model/typed_input.dart' show editTextOf, readImported;
export 'src/model/xlsx_writer.dart' show columnUnits, isExcelDateFormat, sheetToXlsx;
